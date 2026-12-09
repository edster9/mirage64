; ============================================================================
; Mirage 64 — MAZE3D, a first-person maze (sw/demos/maze3d.s)
; ============================================================================
;     RUN "DEMOS/MAZE3D"
;     pad or arrow keys (or W A S D): walk and turn     T or START: the tour
;     Q or ESC (SELECT): back to BASIC
;
; Not a game: a proof that a Wolfenstein 3D-style view runs on a 6502. It starts
; with a tour through the maze; touch the pad or the arrows to walk yourself.
; The dashboard shows frames per second, how many it could draw without the
; screen's 60 limit, and the share of a 60th of a second spent casting the rays
; and drawing the columns. Every 5 seconds it prints that on the serial port.
;
; How (a raycaster, the way Wolfenstein 3D did it):
;   - the maze is a 16 x 16 grid; for each of the 160 columns of the view a
;     ray goes out from the player and steps from grid line to grid line (only
;     additions: the step between lines along a ray is a table) until it enters
;     a wall cell. Its distance (corrected for the "fisheye" of a flat screen)
;     gives the wall's height on the screen, where it hit gives the column of
;     the wall's texture
;   - the picture has 4 bits per pixel (16 colors): one byte is two pixels, so
;     a 2-pixel-wide column costs one byte a row, and the data port's step of
;     160 (one row) walks down the column by itself: ceiling (a run of STAs), the
;     wall (each byte a texel, stepping through the texture in 8.8 fixed point),
;     floor. Two pictures, swapped in the blank, as in SPIN3D
;   - textures: 64 x 64, two kinds (brick, stone), each lit and shaded (walls
;     facing east or west are darker): sw/tools/make_maze3d_data.py
;
; MAZE3DB (built with USE_BLIT, Phase 17): the same, drawn by the blitter ($D800).
; Two fill jobs paint the ceiling half and the floor half; each wall column is
; one copy job: from the texture column in RAM, down the picture (step 160),
; the source stepping by the same 8.8 texels a row. The job is handed over right
; after its ray is cast: the blitter draws column x while the CPU casts ray x+1.
; It takes over the machine (loads at $1000) and leaves through BASIC's cold start.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

BUF0    = $02000                ; the two pictures: 4-bit, 320 x 176 (160 bytes a row)
BUF1    = $08E00
STEP160 = $D0                   ; the port's step code 13: 160 (one row down)
CEILB   = CEIL << 4 | CEIL      ; (two pixels a byte)
FLOORB  = FLOOR << 4 | FLOOR
; walking: 12/256ths of a cell a 60th (2.8 cells a second): the dt x 12 below
COLS    = 160                   ; rays: 2-pixel columns
VIEW_H  = 176                   ; rows of picture
TURN    = 6                     ; turning: 1024ths of a circle a 60th
MARGIN  = 70                    ; how close to a wall you may walk (1/256ths of a cell)
DASH    = 22
C_DASH  = $6E
C_VAL   = $61
C_TITLE = $67

; ---- Zero page ---------------------------------------------------------------
tmp     = $10
tmp2    = $11
tmp3    = $12
tmp4    = $13
ptr     = $14                   ; (2)
ptr2    = $16                   ; (2)
pa      = $18                   ; (2) the player's heading, 0..1023 (0 east, 256 south)
posx    = $1A                   ; (2) position, cells (high byte) and 256ths
posy    = $1C                   ; (2)
ra      = $1E                   ; (2) a ray's angle
cs      = $20                   ; its cos, sin (-127..127)
sn      = $21
ddx     = $22                   ; (2) distance along the ray between x grid lines
ddy     = $24                   ; (2) ... y grid lines
sdx     = $26                   ; (2) distance to the next x grid line
sdy     = $28                   ; (2)
mi      = $2A                   ; the map cell (y x 16 + x)
stepx   = $2B                   ; +1 / -1
stepy   = $2C                   ; +16 / -16
side    = $2D                   ; 0: hit an x grid line (east/west face), 1: y
dist    = $2E                   ; (2) along the ray, 256ths of a cell
perp    = $30                   ; (2) straight ahead (no fisheye)
hgt     = $32                   ; (2) the wall's height on the screen
dvl     = $34                   ; texels a row (8.8): wall loop operands
dvh     = $35
uu      = $36                   ; the texture column
tz      = $37                   ; (2) the texture column's address: (tz),y
col     = $39
kind    = $3A
back    = $3B
bufhi   = $3C
dt      = $3D
last_fr = $3E
win_st  = $3F
old_spd = $40
padold  = $41
tour    = $42                   ; 1: touring
tcmd    = $43                   ; the tour's command
trem    = $44                   ; (2) what's left of it
vec     = $46                   ; (2) jump vector
ma      = $48
mb      = $49
mvx     = $4A                   ; a move (signed)
mvy     = $4B
secs    = $4C
stl     = $50                   ; (2) time stamps (scan lines)
t0      = $52
t1      = $54
wF      = $56                   ; (2) this window: pictures
wR      = $58                   ; (3) lines casting rays
wD      = $5B                   ; (3) lines drawing
wW      = $5E                   ; (2) frames
tF      = $60                   ; (2) 5-second sums for the serial report
tR      = $62                   ; (3)
tD      = $65                   ; (3)
tW      = $68                   ; (2)
na      = $70                   ; (3) 24-bit arithmetic
nb      = $73
nrem    = $76
mcand   = $79
mlt     = $7C                   ; (2)
pcolor  = $7E
nw      = $7F
r_fps   = $80                   ; (2 each) the results
r_could = $82
r_pr    = $84
r_pd    = $86
st_F    = $88                   ; (2) the numbers results works from
st_W    = $8A                   ; (2)
st_R    = $8C                   ; (3)
st_D    = $8F                   ; (3)
fdx     = $92                   ; (2) a fraction to the next grid line (0..256)

; ---- RAM -------------------------------------------------------------------------
C_TZL   = $0400                 ; each column's: texture column address,
C_TZH   = $04A0
C_DVL   = $0540                 ;   texels a row,
C_DVH   = $05E0
C_V0L   = $0680                 ;   first texel (8.8),
C_V0H   = $0720
C_NC    = $07C0                 ;   rows of ceiling, wall, floor
C_NW    = $0860
C_NF    = $0900
decbuf  = $09A0                 ; (8)
SQ1L    = $C000                 ; quarter squares (page-aligned)
SQ1H    = $C200
SQ2L    = $C400
SQ2H    = $C600
pal_save = $C800                ; (512)

.segment "LOADADDR"
        .word start
.segment "CODE"

start:  cld
        lda SPEED
        sta old_spd
        lda #3
        sta SPEED
        jsr copy_tables
        jsr save_palette
        jsr set_palette
        jsr text_setup
        lda #0
        sta VID_SPRITES
        sta VID_BACKDROP
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        lda #$20                ; palette offset 2: the bitmap's 16 colors are entries 32..47
        sta VID_L0+LR_HSCROLL+1
        lda #<(BUF0 >> 9)
        sta VID_L0+LR_TILEBASE
        lda #LM_BITMAP | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        lda #$FF
        sta padold
        lda #1
        sta back
        jsr set_back
        jsr tour_start
        lda #0
        sta wF
        sta wF+1
        ldx #tW + 1 - wR
@z:     sta wR,x
        dex
        bpl @z
        sta secs
        lda VID_FRAME
        sta last_fr
        sta win_st
        lda #1
        sta dt
        lda #<t_banner
        ldx #>t_banner
        jsr ser_puts

frame:  jsr stamp
        lda stl
        sta t0
        lda stl+1
        sta t0+1
        jsr rays
        jsr stamp
        lda stl
        sta t1
        lda stl+1
        sta t1+1
        jsr draw
        jsr stamp
        ldx #t0
        ldy #t1
        jsr elapsed
        ldy #wR
        jsr add24
        ldx #t1
        ldy #stl
        jsr elapsed
        ldy #wD
        jsr add24
        inc wF
        bne @f
        inc wF+1
@f:     jsr flip
        jsr after
        jmp frame

; ============================================================================
; The rays: for each column, how far is the wall, and which texture column
; ============================================================================
rays:
.ifdef USE_BLIT
        jsr fill_bg             ; ceiling and floor: two fill jobs (the walls go over them)
.endif
        ldx #0
@c:     stx col
        clc
        lda pa
        adc CANGL,x
        sta ra
        lda pa+1
        adc CANGH,x
        and #3
        sta ra+1
        jsr cast
        ldx col
.ifdef USE_BLIT
        jsr blit_col            ; this column's wall: a job for the blitter
        ldx col
.endif
        inx
        cpx #COLS
        bne @c
        rts

cast:   ; sin, cos (cos = the table 256 further on)
        clc
        lda #<SINT
        adc ra
        sta ptr
        lda #>SINT
        adc ra+1
        sta ptr+1
        ldy #0
        lda (ptr),y
        sta sn
        inc ptr+1
        lda (ptr),y
        sta cs
        ; 1/|cos| and 1/|sin| (= 1/|cos| of the angle 90 degrees back)
        clc
        lda #<DDL
        adc ra
        sta ptr
        lda #>DDL
        adc ra+1
        sta ptr+1
        lda (ptr),y
        sta ddx
        clc
        lda #<DDH
        adc ra
        sta ptr
        lda #>DDH
        adc ra+1
        sta ptr+1
        lda (ptr),y
        sta ddx+1
        lda ra+1
        clc
        adc #3                  ; + 768
        and #3
        sta tmp
        clc
        lda #<DDL
        adc ra
        sta ptr
        lda #>DDL
        adc tmp
        sta ptr+1
        lda (ptr),y
        sta ddy
        clc
        lda #<DDH
        adc ra
        sta ptr
        lda #>DDH
        adc tmp
        sta ptr+1
        lda (ptr),y
        sta ddy+1
        ; the cell we are in
        lda posy+1
        asl
        asl
        asl
        asl
        ora posx+1
        sta mi
        ; x: which way, and how far to the first grid line
        lda cs
        bmi @xl
        lda #1
        sta stepx
        lda #0                  ; 256 - fraction
        sec
        sbc posx
        sta fdx
        lda #1
        sbc #0
        sta fdx+1
        jmp @xd
@xl:    lda #$FF
        sta stepx
        lda posx
        sta fdx
        lda #0
        sta fdx+1
@xd:    lda ddx
        sta ptr2
        lda ddx+1
        sta ptr2+1
        jsr scale16             ; fdx x ddx / 256
        sta sdx
        stx sdx+1
        lda sn
        bmi @yu
        lda #16
        sta stepy
        lda #0
        sec
        sbc posy
        sta fdx
        lda #1
        sbc #0
        sta fdx+1
        jmp @yd
@yu:    lda #$F0
        sta stepy
        lda posy
        sta fdx
        lda #0
        sta fdx+1
@yd:    lda ddy
        sta ptr2
        lda ddy+1
        sta ptr2+1
        jsr scale16
        sta sdy
        stx sdy+1
        ; step from grid line to grid line until a wall
@dda:   lda sdx
        cmp sdy
        lda sdx+1
        sbc sdy+1
        bcs @ys
        lda mi                  ; across an x grid line
        clc
        adc stepx
        sta mi
        tay
        lda MAP,y
        bne @hx
        clc
        lda sdx
        adc ddx
        sta sdx
        lda sdx+1
        adc ddx+1
        sta sdx+1
        jmp @dda
@hx:    sta kind
        lda #0
        sta side
        lda sdx
        sta dist
        lda sdx+1
        sta dist+1
        jmp hit
@ys:    lda mi                  ; across a y grid line
        clc
        adc stepy
        sta mi
        tay
        lda MAP,y
        bne @hy
        clc
        lda sdy
        adc ddy
        sta sdy
        lda sdy+1
        adc ddy+1
        sta sdy+1
        jmp @dda
@hy:    sta kind
        lda #1
        sta side
        lda sdy
        sta dist
        lda sdy+1
        sta dist+1

hit:    ; straight-ahead distance: dist x cos(the column's angle)
        ldx col
        lda CCOS,x
        sta fdx
        lda #0
        sta fdx+1
        lda dist
        sta ptr2
        lda dist+1
        sta ptr2+1
        jsr scale16
        sta perp
        stx perp+1
        ; height and texels a row: tables by perp / 4 (64ths of a cell, 0..1023)
        lda perp+1
        cmp #16
        bcc @in
        lda #$FF
        sta perp
        lda #$0F
        sta perp+1
@in:    lda perp+1
        lsr
        sta tmp
        lda perp
        ror
        lsr tmp
        ror
        tay                     ; index, low 8 bits
        lda tmp                 ; index bits 9..8 -> page
        sta tmp2
        lda #<HTL
        sta ptr
        clc
        lda #>HTL
        adc tmp2
        sta ptr+1
        lda (ptr),y
        sta hgt
        lda #<HTH
        sta ptr
        clc
        lda #>HTH
        adc tmp2
        sta ptr+1
        lda (ptr),y
        sta hgt+1
        lda #<DVTL
        sta ptr
        clc
        lda #>DVTL
        adc tmp2
        sta ptr+1
        lda (ptr),y
        ldx col
        sta C_DVL,x
        sta dvl
        lda #<DVTH
        sta ptr
        clc
        lda #>DVTH
        adc tmp2
        sta ptr+1
        lda (ptr),y
        sta C_DVH,x
        ; where along the wall: the other coordinate at the hit, its fraction
        lda dist
        sta ptr2
        lda dist+1
        sta ptr2+1
        lda side
        bne @hy2
        lda sn                  ; x face: y = posy + dist x sin
        jsr along
        clc
        bit sn
        bmi @ym
        adc posy
        jmp @u
@ym:    eor #$FF
        sec
        adc posy
        jmp @u
@hy2:   lda cs                  ; y face: x = posx + dist x cos
        jsr along
        clc
        bit cs
        bmi @xm
        adc posx
        jmp @u
@xm:    eor #$FF
        sec
        adc posx
@u:     lsr
        lsr
        sta uu                  ; 0..63
        ; the texture column: (lit or shaded) + u x 64
        ldy kind
        dey
        lda side
        bne @dark
        lda TEXL_L,y
        sta tz
        lda TEXL_H,y
        jmp @tx
@dark:  lda TEXD_L,y
        sta tz
        lda TEXD_H,y
@tx:    sta tz+1
        lda uu
        lsr
        lsr                     ; u / 4: pages
        clc
        adc tz+1
        sta tz+1
        lda uu
        and #3
        lsr
        ror
        ror                     ; (u & 3) x 64
        clc
        adc tz
        sta tz
        bcc @t2
        inc tz+1
@t2:    ldx col
        lda tz
        sta C_TZL,x
        lda tz+1
        sta C_TZH,x
        ; the rows: ceiling, wall, floor
        lda hgt+1
        bne @tall
        lda hgt
        cmp #VIEW_H
        bcs @tall
        sta C_NW,x
        lda #VIEW_H
        sec
        sbc hgt
        lsr
        sta C_NC,x
        lda #VIEW_H
        sec
        sbc C_NC,x
        sec
        sbc hgt
        sta C_NF,x
        lda #0
        sta C_V0L,x
        sta C_V0H,x
        rts
@tall:  lda #0                  ; taller than the view: start part way into the texture
        sta C_NC,x
        sta C_NF,x
        lda #VIEW_H
        sta C_NW,x
        sec                     ; skipped rows: (h - 176) / 2; first texel = that x dv
        lda hgt
        sbc #VIEW_H
        sta tmp
        lda hgt+1
        sbc #0
        lsr
        sta tmp2
        ror tmp
        lda tmp
        ldy dvl
        jsr umul8               ; low byte x dv
        stx ptr
        sta ptr+1
        lda tmp2
        ldy dvl
        jsr umul8               ; high byte x dv: x 256
        txa
        clc
        adc ptr+1
        ldx col
        sta C_V0H,x
        lda ptr
        sta C_V0L,x
        rts

; dist (ptr2) x |A| / 128, low byte (only the fraction matters)
along:  bpl @p
        eor #$FF
        clc
        adc #1
@p:     sta fdx
        lda #0
        sta fdx+1
        jsr scale16             ; dist x |s| / 256
        asl                     ; x 2
        rts

; (fdx: 0..256) x (ptr2: 16 bits) / 256 -> A low, X high
scale16:
        lda fdx+1
        beq @m
        lda ptr2                ; x 256 / 256
        ldx ptr2+1
        rts
@m:     lda fdx
        ldy ptr2
        jsr umul8
        sta tmp4                ; (low x f) / 256
        lda fdx
        ldy ptr2+1
        jsr umul8               ; high x f: A high, X low
        sta tmp3
        txa
        clc
        adc tmp4
        pha
        lda tmp3
        adc #0
        tax
        pla
        rts

; unsigned A x Y -> A high, X low (quarter squares)
umul8:  sta um1+1
        sta um3+1
        eor #$FF
        sta um2+1
        sta um4+1
        sec
um1:    lda SQ1L,y
um2:    sbc SQ2L,y
        tax
um3:    lda SQ1H,y
um4:    sbc SQ2H,y
        rts

; signed A x Y -> A high, X low
smul8:  sta ma
        sty mb
        jsr umul8
        bit ma
        bpl @1
        sec
        sbc mb
@1:     bit mb
        bpl @2
        sec
        sbc ma
@2:     rts

; ============================================================================
; Drawing: each column top to bottom, the port stepping 160 (one row)
; ============================================================================
.ifdef USE_BLIT
; ============================================================================
; The blitter draws (MAZE3DB): the jobs were handed over with the rays; here
; only wait for the last ones to finish (that wait is the "draw" time)
; ============================================================================
draw:
@w:     bit BLT_STATUS
        bmi @w
        rts

; ceiling (rows 0-87) and floor (88-175): one fill job each, 160 bytes x 88 rows;
; then the registers every wall job shares: down a column, one row of texels
fill_bg:
        lda #0
        sta BLT_DST
        sta BLT_DST+2
        sta BLT_DSTEP+1
        sta BLT_DROW+1
        sta BLT_WIDTH+1
        sta BLT_HEIGHT+1
        lda bufhi
        sta BLT_DST+1
        lda #1
        sta BLT_DSTEP
        lda #COLS
        sta BLT_DROW
        sta BLT_WIDTH
        lda #VIEW_H / 2
        sta BLT_HEIGHT
        lda #CEILB
        sta BLT_VALUE
        lda #BM_FILL
        sta BLT_MODE
        sta BLT_GO
        lda #<(VIEW_H / 2 * COLS)
        sta BLT_DST
        lda bufhi
        clc
        adc #>(VIEW_H / 2 * COLS)
        sta BLT_DST+1
        lda #FLOORB
        sta BLT_VALUE
        sta BLT_GO              ; (waits for the ceiling job to start: the CPU is held)
        lda #COLS               ; the walls: step one row down, one column a job
        sta BLT_DSTEP
        lda #1
        sta BLT_HEIGHT
        lda #0
        sta BLT_SSTEP+2
        lda #BM_COPY
        sta BLT_MODE
        rts

; column X's wall: C_NW rows from row C_NC, the texture column from texel C_V0
blit_col:
        ldy C_NW,x
        beq @none
        sty BLT_WIDTH
        ldy C_NC,x
        txa
        clc
        adc R160L,y             ; the top: picture + column + rows x 160
        sta BLT_DST
        lda R160H,y
        adc bufhi
        sta BLT_DST+1
        lda C_V0L,x             ; the source: texture column + first texel (8.8)
        sta BLT_SRC
        lda C_TZL,x
        clc
        adc C_V0H,x
        sta BLT_SRC+1
        lda C_TZH,x
        adc #0
        sta BLT_SRC+2
        lda C_DVL,x             ; texels a row (8.8)
        sta BLT_SSTEP
        lda C_DVH,x
        sta BLT_SSTEP+1
        sta BLT_GO
@none:  rts
R160L:
.repeat VIEW_H + 1, i
        .byte <(i * COLS)
.endrep
R160H:
.repeat VIEW_H + 1, i
        .byte >(i * COLS)
.endrep

.else
draw:   ldx #0
@c:     stx col
        stx VID_ADDR_L          ; the column's top: picture + column
        lda bufhi
        sta VID_ADDR_M
        lda #STEP160
        sta VID_ADDR_H
        ldy C_NC,x
        beq @w
        lda FENT_L,y
        sta vec
        lda FENT_H,y
        sta vec+1
        lda #CEILB
        jsr jvec
        ldx col
@w:     ldy C_NW,x
        beq @f
        lda WENT_L,y
        sta vec
        lda WENT_H,y
        sta vec+1
        lda C_TZL,x
        sta tz
        lda C_TZH,x
        sta tz+1
        lda C_DVL,x
        sta dvl
        lda C_DVH,x
        sta dvh
        ldy C_V0H,x             ; Y: the texel, X: its fraction
        lda C_V0L,x
        tax
        clc
        jsr jvec
        ldx col
@f:     ldy C_NF,x
        beq @n
        lda FENT_L,y
        sta vec
        lda FENT_H,y
        sta vec+1
        lda #FLOORB
        jsr jvec
        ldx col
@n:     inx
        cpx #COLS
        bne @c
        rts
jvec:   jmp (vec)

; 176 rows of wall: a texel, then the next one (8.8: X the fraction, Y the texel)
wall_top:
.repeat VIEW_H
        lda (tz),y
        sta VID_DATA
        txa
        adc dvl
        tax
        tya
        adc dvh
        tay
.endrep
wall_end:
        rts
; 176 rows of one color
fill_top:
.repeat VIEW_H
        sta VID_DATA
.endrep
fill_end:
        rts
WENT_L:
.repeat VIEW_H + 1, i
        .byte <(wall_end - 13 * i)
.endrep
WENT_H:
.repeat VIEW_H + 1, i
        .byte >(wall_end - 13 * i)
.endrep
FENT_L:
.repeat VIEW_H + 1, i
        .byte <(fill_end - 3 * i)
.endrep
FENT_H:
.repeat VIEW_H + 1, i
        .byte >(fill_end - 3 * i)
.endrep
.endif

; ============================================================================
; The picture swap, the clock, walking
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
set_back:
        ldx back
        lda bufhi_t,x
        sta bufhi
        rts
tbase:  .byte <(BUF0 >> 9), <(BUF1 >> 9)
bufhi_t: .byte >(BUF0 & $FFFF), >(BUF1 & $FFFF)

after:  lda VID_FRAME
        sec
        sbc last_fr
        bne @nz
        lda #1
@nz:    cmp #5
        bcc @d
        lda #4
@d:     sta dt
        lda VID_FRAME
        sta last_fr
        jsr keys
        lda tour
        beq @m
        jsr tour_step
        jmp @t
@m:     jsr walk
@t:     lda VID_FRAME
        sec
        sbc win_st
        cmp #60
        bcc @r
        sta wW
        lda #0
        sta wW+1
        lda VID_FRAME
        sta win_st
        jmp second
@r:     rts

; ---- Keys: T tour, Q / Esc quit (the walking keys are read as held: walk) ------
keys:   jsr K_CHKIN
        bcc @pad
        cmp #'T'
        beq @tour
        cmp #'t'
        beq @tour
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
        lsr
        lsr
        lsr                     ; START
        bcs @tour
        rts
@tour:  jmp tour_start
@quit:  jmp leave

; ---- Walking yourself: pad or keyboard; any of them ends the tour ---------------
; Held keys: the keyboard's key map (KBD_KEYS: key n = bit n & 7 of byte n / 8).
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
controls:                       ; -> mvx = turn (-1, 0, 1), mvy = walk (-1, 0, 1)
        lda #0
        sta mvx
        sta mvy
        lda PAD1
        ora PAD2
        sta tmp
        lda tmp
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
@u:     inc mvy
@nu:    lda tmp
        and #%01000000          ; DOWN
        bne @dn
        lda KEYBIT(KEY_DOWN)
        and #KEYMASK(KEY_DOWN)
        bne @dn
        lda KEYBIT(KEY_S)
        and #KEYMASK(KEY_S)
        beq @nd
@dn:    dec mvy
@nd:    rts

walk:   jsr controls
        ; turn
        lda mvx
        beq @w
        ldy dt
@t:     lda mvx
        bmi @tl
        clc
        lda pa
        adc #TURN
        sta pa
        bcc @tn
        inc pa+1
        jmp @tn
@tl:    sec
        lda pa
        sbc #TURN
        sta pa
        bcs @tn
        dec pa+1
@tn:    lda pa+1
        and #3
        sta pa+1
        dey
        bne @t
@w:     lda mvy
        beq @r
        ; the step: SPEED x dt, forwards or back, along the heading
        lda dt
        asl
        asl
        sta tmp                 ; dt x 4
        asl
        clc
        adc tmp                 ; dt x 12
        ldx mvy
        bpl @fw
        eor #$FF
        clc
        adc #1
@fw:    sta tmp3                ; the step (signed)
        jsr heading             ; cs, sn of pa
        lda cs
        ldy tmp3
        jsr mul7
        sta mvx
        lda sn
        ldy tmp3
        jsr mul7
        sta mvy
        jsr try_x
        jsr try_y
@r:     rts

; cos, sin of the heading
heading:
        clc
        lda #<SINT
        adc pa
        sta ptr
        lda #>SINT
        adc pa+1
        sta ptr+1
        ldy #0
        lda (ptr),y
        sta sn
        inc ptr+1
        lda (ptr),y
        sta cs
        rts

; (A x Y) >> 7, signed
mul7:   jsr smul8
        sta tmp
        txa
        asl
        lda tmp
        rol
        rts

; Move x by mvx if the cell a margin ahead is free (y the same)
try_x:  lda mvx
        beq @r
        ldx #0
        cmp #$80
        bcc @p
        dex
@p:     clc
        adc posx
        sta tmp
        txa
        adc posx+1
        sta tmp2                ; the new x
        lda mvx                 ; the probe: new x +- margin
        bmi @neg
        clc
        lda tmp
        adc #MARGIN
        lda tmp2
        adc #0
        jmp @c
@neg:   sec
        lda tmp
        sbc #MARGIN
        lda tmp2
        sbc #0
@c:     sta ptr
        lda posy+1
        asl
        asl
        asl
        asl
        ora ptr
        tay
        lda MAP,y
        bne @r
        lda tmp
        sta posx
        lda tmp2
        sta posx+1
@r:     rts
try_y:  lda mvy
        beq @r
        ldx #0
        cmp #$80
        bcc @p
        dex
@p:     clc
        adc posy
        sta tmp
        txa
        adc posy+1
        sta tmp2
        lda mvy
        bmi @neg
        clc
        lda tmp
        adc #MARGIN
        lda tmp2
        adc #0
        jmp @c
@neg:   sec
        lda tmp
        sbc #MARGIN
        lda tmp2
        sbc #0
@c:     asl
        asl
        asl
        asl
        ora posx+1
        tay
        lda MAP,y
        bne @r
        lda tmp
        sta posy
        lda tmp2
        sta posy+1
@r:     rts

; ---- The tour: turn, walk, turn, walk ... (any walking key ends it) --------------
tour_start:
        lda #<START_X
        sta posx
        lda #>START_X
        sta posx+1
        lda #<START_Y
        sta posy
        lda #>START_Y
        sta posy+1
        lda #<START_A
        sta pa
        lda #>START_A
        sta pa+1
        lda #1
        sta tour
        lda #$FF
        sta tcmd
        jsr next_cmd
        jmp show_mode

next_cmd:
        inc tcmd
        ldx tcmd
        cpx #TOUR_N
        bcc @n
        jmp tour_start          ; round again
@n:     lda TOURL,x
        sta trem
        lda TOURH,x
        sta trem+1
        rts

tour_step:
        jsr controls
        lda mvx
        ora mvy
        beq @go
        lda #0                  ; a key: walk yourself
        sta tour
        jmp show_mode
@go:    ldx tcmd
        lda TOURK,x
        bne @walk
        ; turn: TURN x dt towards the target, at most what's left
        lda dt
        asl
        sta tmp
        asl
        clc
        adc tmp                 ; dt x 6
        sta tmp                 ; this frame's turn
        lda trem+1
        bmi @tleft
        lda trem+1              ; right: min(rem, step)
        bne @tr
        lda trem
        cmp tmp
        bcs @tr
        sta tmp
@tr:    clc
        lda pa
        adc tmp
        sta pa
        lda pa+1
        adc #0
        and #3
        sta pa+1
        sec
        lda trem
        sbc tmp
        sta trem
        lda trem+1
        sbc #0
        sta trem+1
        jmp @done
@tleft: lda #0                  ; left: rem is negative
        sec
        sbc trem
        sta tmp2                ; |rem| (low; turns are at most 512)
        lda #0
        sbc trem+1
        bne @tl2
        lda tmp2
        cmp tmp
        bcs @tl2
        sta tmp
@tl2:   sec
        lda pa
        sbc tmp
        sta pa
        lda pa+1
        sbc #0
        and #3
        sta pa+1
        clc
        lda trem
        adc tmp
        sta trem
        lda trem+1
        adc #0
        sta trem+1
        jmp @done
@walk:  ; walk: SPEED x dt along the (axis-aligned) heading, at most what's left
        lda dt
        asl
        asl
        sta tmp
        asl
        clc
        adc tmp                 ; dt x 12
        sta tmp
        lda trem+1
        bne @wg
        lda trem
        cmp tmp
        bcs @wg
        sta tmp
@wg:    sec
        lda trem
        sbc tmp
        sta trem
        lda trem+1
        sbc #0
        sta trem+1
        lda pa+1                ; 0 east, 1 south, 2 west, 3 north
        beq @e
        cmp #1
        beq @s
        cmp #2
        beq @wst
        sec                     ; north: y -= step
        lda posy
        sbc tmp
        sta posy
        bcs @done
        dec posy+1
        jmp @done
@e:     clc
        lda posx
        adc tmp
        sta posx
        bcc @done
        inc posx+1
        jmp @done
@s:     clc
        lda posy
        adc tmp
        sta posy
        bcc @done
        inc posy+1
        jmp @done
@wst:   sec
        lda posx
        sbc tmp
        sta posx
        bcs @done
        dec posx+1
@done:  lda trem
        ora trem+1
        bne @r
        jmp next_cmd
@r:     rts

; ============================================================================
; Timing and results (as in SPIN3D)
; ============================================================================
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
@pos:   cmp #$20
        bcc @ok
        lda #0
        sta tmp
@ok:    tax
        lda tmp
        rts

add24:  clc
        adc 0,y
        sta 0,y
        txa
        adc 1,y
        sta 1,y
        lda 2,y
        adc #0
        sta 2,y
        rts

; A second is over: the dashboard; every 5 seconds, the serial port
second: lda wF
        sta st_F
        lda wF+1
        sta st_F+1
        lda wW
        sta st_W
        lda wW+1
        sta st_W+1
        ldx #2
@c:     lda wR,x
        sta st_R,x
        lda wD,x
        sta st_D,x
        dex
        bpl @c
        jsr results
        jsr show_results
        ; add to the 5-second sums
        clc
        lda tF
        adc wF
        sta tF
        lda tF+1
        adc wF+1
        sta tF+1
        clc
        lda tW
        adc wW
        sta tW
        lda tW+1
        adc #0
        sta tW+1
        clc
        lda tR
        adc wR
        sta tR
        lda tR+1
        adc wR+1
        sta tR+1
        lda tR+2
        adc wR+2
        sta tR+2
        clc
        lda tD
        adc wD
        sta tD
        lda tD+1
        adc wD+1
        sta tD+1
        lda tD+2
        adc wD+2
        sta tD+2
        lda #0
        ldx #wW + 1 - wF
@z:     sta wF,x
        dex
        bpl @z
        inc secs
        lda secs
        cmp #5
        bcc @r
        lda #0
        sta secs
        jmp report
@r:     rts

report: lda tF
        sta st_F
        lda tF+1
        sta st_F+1
        lda tW
        sta st_W
        lda tW+1
        sta st_W+1
        ldx #2
@c:     lda tR,x
        sta st_R,x
        lda tD,x
        sta st_D,x
        dex
        bpl @c
        jsr results
        lda #0
        ldx #tW + 1 - tF
@z:     sta tF,x
        dex
        bpl @z
        lda #<t_sfps
        ldx #>t_sfps
        jsr ser_puts
        lda r_fps
        ldx r_fps+1
        ldy #3
        jsr ser_num
        lda #<t_scould
        ldx #>t_scould
        jsr ser_puts
        lda r_could
        ldx r_could+1
        ldy #4
        jsr ser_num
        lda #<t_srays
        ldx #>t_srays
        jsr ser_puts
        lda r_pr
        ldx r_pr+1
        ldy #3
        jsr ser_num
        lda #<t_sdraw
        ldx #>t_sdraw
        jsr ser_puts
        lda r_pd
        ldx r_pd+1
        ldy #4
        jsr ser_num
        lda #<t_spct
        ldx #>t_spct
        jmp ser_puts

; fps = F x 60 / W; could = F x 31500 / (R + D); R% = R x 4 / (F x 21)
results:
        lda st_F
        ora st_F+1
        bne @go
        ldx #7
        lda #0
@z:     sta r_fps,x
        dex
        bpl @z
        rts
@go:    jsr na_F
        lda #60
        ldx #0
        jsr mul_n
        lda st_W
        sta nb
        lda st_W+1
        sta nb+1
        lda #0
        sta nb+2
        jsr round_div
        lda na
        sta r_fps
        lda na+1
        sta r_fps+1
        jsr na_F
        lda #<31500
        ldx #>31500
        jsr mul_n
        clc
        lda st_R
        adc st_D
        sta nb
        lda st_R+1
        adc st_D+1
        sta nb+1
        lda st_R+2
        adc st_D+2
        sta nb+2
        ora nb
        ora nb+1
        beq @nd
        jsr div24
        lda na
        sta r_could
        lda na+1
        sta r_could+1
@nd:    ldx #0
        jsr share
        sta r_pr
        stx r_pr+1
        ldx #3
        jsr share
        sta r_pd
        stx r_pd+1
        rts

share:  lda st_R,x
        sta na
        lda st_R+1,x
        sta na+1
        lda st_R+2,x
        sta na+2
        lda #4
        ldx #0
        jsr mul_n
        lda st_F
        sta mlt
        lda st_F+1
        sta mlt+1
        lda #21
        sta mcand
        lda #0
        sta mcand+1
        sta mcand+2
        sta nb
        sta nb+1
        sta nb+2
        ldx #16
@m:     lsr mlt+1
        ror mlt
        bcc @n
        clc
        lda nb
        adc mcand
        sta nb
        lda nb+1
        adc mcand+1
        sta nb+1
        lda nb+2
        adc mcand+2
        sta nb+2
@n:     asl mcand
        rol mcand+1
        rol mcand+2
        dex
        bne @m
        jsr round_div
        lda na
        ldx na+1
        rts

na_F:   lda st_F
        sta na
        lda st_F+1
        sta na+1
        lda #0
        sta na+2
        rts

mul_n:  sta mlt
        stx mlt+1
        lda na
        sta mcand
        lda na+1
        sta mcand+1
        lda na+2
        sta mcand+2
        lda #0
        sta na
        sta na+1
        sta na+2
        ldx #16
@l:     lsr mlt+1
        ror mlt
        bcc @n
        clc
        lda na
        adc mcand
        sta na
        lda na+1
        adc mcand+1
        sta na+1
        lda na+2
        adc mcand+2
        sta na+2
@n:     asl mcand
        rol mcand+1
        rol mcand+2
        dex
        bne @l
        rts

round_div:
        lda nb+2
        lsr
        sta mcand+2
        lda nb+1
        ror
        sta mcand+1
        lda nb
        ror
        clc
        adc na
        sta na
        lda mcand+1
        adc na+1
        sta na+1
        lda mcand+2
        adc na+2
        sta na+2
div24:  lda #0
        sta nrem
        sta nrem+1
        sta nrem+2
        ldx #24
@l:     asl na
        rol na+1
        rol na+2
        rol nrem
        rol nrem+1
        rol nrem+2
        sec
        lda nrem
        sbc nb
        tay
        lda nrem+1
        sbc nb+1
        sta tmp
        lda nrem+2
        sbc nb+2
        bcc @n
        sta nrem+2
        lda tmp
        sta nrem+1
        sty nrem
        inc na
@n:     dex
        bne @l
        rts

; ---- Serial and numbers ---------------------------------------------------------
ser_putc:
        bit UART_STATUS
        bvc ser_putc
        sta UART_DATA
        rts
ser_puts:
        sta ptr2
        stx ptr2+1
        ldy #0
@l:     lda (ptr2),y
        beq @r
        jsr ser_putc
        iny
        bne @l
@r:     rts
ser_num:
        sty nw
        jsr to_dec
        ldx #0
@l:     lda decbuf,x
        jsr ser_putc
        inx
        cpx nw
        bne @l
        rts
to_dec: sta na
        stx na+1
        ldx nw
        dex
@d:     lda #0
        ldy #16
@b:     asl na
        rol na+1
        rol
        cmp #10
        bcc @k
        sbc #10
        inc na
@k:     dey
        bne @b
        ora #'0'
        sta decbuf,x
        dex
        bmi @r
        lda na
        ora na+1
        bne @d
        lda #' '
@sp:    sta decbuf,x
        dex
        bpl @sp
@r:     rts

; ============================================================================
; The dashboard
; ============================================================================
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
        lda #$01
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
        ldy #<t_fps
        sty ptr
        ldy #>t_fps
        sty ptr+1
        jsr print_at
        lda #DASH+3
        ldx #1
        ldy #<t_shares
        sty ptr
        ldy #>t_shares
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

show_mode:
        lda #C_TITLE
        sta pcolor
        ldy #<t_tour
        sty ptr
        ldy #>t_tour
        sty ptr+1
        lda tour
        bne @a
        ldy #<t_walk
        sty ptr
        ldy #>t_walk
        sty ptr+1
@a:     lda #DASH
        ldx #34
        jmp print_at

show_results:
        lda #C_VAL
        sta pcolor
        lda #DASH+2
        ldx #19
        jsr text_pos
        lda r_fps
        ldx r_fps+1
        ldy #3
        jsr put_num
        lda #DASH+2
        ldx #34
        jsr text_pos
        lda r_could
        ldx r_could+1
        ldy #5
        jsr put_num
        lda #DASH+3
        ldx #7
        jsr text_pos
        lda r_pr
        ldx r_pr+1
        ldy #3
        jsr put_num
        lda #DASH+3
        ldx #19
        jsr text_pos
        lda r_pd
        ldx r_pd+1
        ldy #3
        jmp put_num

put_num:
        sty nw
        jsr to_dec
        ldx #0
@l:     lda decbuf,x
        jsr put_ch
        inx
        cpx nw
        bne @l
        rts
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

; ============================================================================
; Setting up, and leaving
; ============================================================================
copy_tables:
        ldx #0
@c:     lda SQ1L_D,x
        sta SQ1L,x
        lda SQ1L_D+256,x
        sta SQ1L+256,x
        lda SQ1H_D,x
        sta SQ1H,x
        lda SQ1H_D+256,x
        sta SQ1H+256,x
        lda SQ2L_D,x
        sta SQ2L,x
        lda SQ2L_D+256,x
        sta SQ2L+256,x
        lda SQ2H_D,x
        sta SQ2H,x
        lda SQ2H_D+256,x
        sta SQ2H+256,x
        inx
        bne @c
        rts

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

leave:  lda #0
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

t_banner: .byte 13, 10, "MAZE3D: A RAYCASTER. EVERY 5 SECONDS: PICTURES A SECOND (FPS), HOW MANY", 13, 10
          .byte "IT COULD DRAW, AND THE SHARE OF A 60TH OF A SECOND CASTING RAYS AND DRAWING.", 13, 10, 0
.ifdef USE_BLIT
t_sfps:   .byte "MAZE3DB FPS", 0
.else
t_sfps:   .byte "MAZE3D  FPS", 0
.endif
t_scould: .byte "  COULD DO", 0
t_srays:  .byte "  RAYS", 0
t_sdraw:  .byte "%  DRAW", 0
t_spct:   .byte "%", 13, 10, 0
t_bye:    .byte "MAZE3D DONE", 13, 10, 0
.ifdef USE_BLIT
t_title:  .byte "MIRAGE 64 MAZE3DB", 0
.else
t_title:  .byte "MIRAGE 64 MAZE3D", 0
.endif
t_tour:   .byte "TOUR", 0
t_walk:   .byte "WALK", 0
t_fps:    .byte "FRAMES PER SECOND       COULD DO", 0
t_shares: .byte "RAYS     %  DRAW     % (OF A 60TH)", 0
t_keys:   .byte "PAD OR ARROWS/WASD: WALK AND TURN", 0
t_keys2:  .byte "T OR START: TOUR     Q OR SELECT: QUIT", 0

.include "maze3d_data.inc"

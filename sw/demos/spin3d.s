; ============================================================================
; Mirage 64 — SPIN3D, a 3D benchmark (sw/demos/spin3d.s)
; ============================================================================
;     RUN "DEMOS/SPIN3D"
;     SPACE (or pad RIGHT): next test   B (pad LEFT): back   H (START): hold
;     Q or ESC (SELECT): back to BASIC      P: freeze the spin (and again: go on)
;
; Spinning wireframe and solid shapes, measured as they spin: how fast could
; the Mirage 64 run a 3D game like Elite? Nine tests, eight seconds each, round
; and round (H holds one). The dashboard at the bottom shows, every second:
;
;   FRAMES PER SECOND   the pictures really shown (the screen shows 60 at most)
;   COULD DO            how many it could draw without that limit
;   ERASE / MATH / DRAW  the share of one 60th of a second each part takes:
;                       wiping the old picture, the 3D math (turning, perspective,
;                       which faces point at us), drawing the new picture
;
; and at the end of every test it prints its averages to the serial port.
;
; How it draws (everything in software: the 6502 at 25 MHz, no helpers):
;   - an 8-bit bitmap, 320 x 176 pixels, TWO of them (double buffering): one is
;     on the screen while the next picture is drawn into the other, and they
;     change places in the blank between two pictures: no flicker, no tearing.
;     Both fit in video memory ($02000 and $0FC00, 56,320 bytes each); the bottom
;     of the screen is the text layer's dashboard, opaque, in front.
;   - lines: Bresenham's way, with the data port's automatic step doing the
;     walking: step 1 along a flat line, step 320 (one row) down a steep one;
;     a pixel costs 14 cycles, plus a few when the line moves sideways.
;   - solid faces: each row is one run of the port (STA VID_DATA, 4 cycles a pixel)
;   - the old picture is wiped by drawing its lines again in black (wireframe),
;     or by clearing the boxes the objects were in (solid)
;
; SPIN3DB (USE_BLIT + USE_MATH, Phase 17 stage 2): the blitter ($D800) draws.
; Each line is one LINE job (the same Bresenham steps as below); each solid face
; one SPANS job: the CPU still works out the edges into the row tables, and the
; blitter reads them from RAM and fills the rows, while the CPU goes on to the
; next face (two sets of tables, used in turn); each wiped box one FILL job.
;   - 3D: each object's turn is a 3 x 3 matrix of sines and cosines; every corner
;     is multiplied by it (9 multiplications, with a quarter-squares table: the
;     6502 has no multiply instruction), moved into place, divided by its depth
;     (a table of 1/z) for perspective. A face is drawn only if its corners go
;     clockwise on the screen (it faces us): hidden faces, hidden lines.
;
; The shapes, tables and scenes come from sw/tools/make_spin3d_data.py.
; It takes over the machine (loads at $1000) and leaves through BASIC's cold start.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Video memory ------------------------------------------------------------
BUF0    = $02000                ; the two pictures (320 x 176, 1 byte a pixel)
BUF1    = $0FC00
VIEW_H  = 176                   ; rows of picture; below them: the dashboard
DUR     = 8                     ; seconds for each test
STEP1   = VID_INCR_1
STEP320 = $E0                   ; the port's step code 14: 320 (one row down)
LIGHTX  = <-44                  ; where the light comes from (up, left, in front)
LIGHTY  = 70
LIGHTZ  = <-97
DASH    = 22                    ; the dashboard's first text row
C_DASH  = $6E                   ; light blue on blue (the C64's colors)
C_VAL   = $61                   ; white on blue
C_TITLE = $67                   ; yellow on blue
MAXLINES = 255                  ; lines remembered per picture (to wipe them)

; ---- Zero page (BASIC's: free while we run) -------------------------------------
tmp     = $10
tmp2    = $11
tmp3    = $12
tmp4    = $13
ptr     = $14                   ; (2)
ptr2    = $16                   ; (2)
ma      = $18                   ; smul8's two numbers
mb      = $19
mabs    = $1A                   ; |m| of the matrix entry being multiplied in
t_lo    = $1B
t_hi    = $1C
back    = $1D                   ; the picture being drawn: 0 or 1
bufhi   = $1E                   ; its video address, bits 15..8
mode    = $1F                   ; 0 lines, 1 solid
scene   = $20
nobj    = $21
rspeed  = $22                   ; how fast the ring turns
hold    = $23                   ; 1: stay on this test
dt      = $24                   ; 60ths of a second since the last picture
last_fr = $25
win_st  = $26                   ; the frame this second began
secs    = $27                   ; seconds into this test
old_spd = $28
padold  = $29
obj     = $2A                   ; the object being worked on
vb      = $2B                   ; its first point in the global lists
fb      = $2C                   ; its first face
nv      = $2D
nf      = $2E
ne      = $2F
vx_p    = $30                   ; (2 each) the shape's lists
vy_p    = $32
vz_p    = $34
nx_p    = $36
ny_p    = $38
nz_p    = $3A
foff_p  = $3C
fidx_p  = $3E
e0_p    = $40
e1_p    = $42
ef0_p   = $44
ef1_p   = $46
mat     = $48                   ; (9) the turn, rows: M00 M01 M02 M10 ... M22 (127 = 1.0)
M00 = mat+0
M01 = mat+1
M02 = mat+2
M10 = mat+3
M11 = mat+4
M12 = mat+5
M20 = mat+6
M21 = mat+7
M22 = mat+8
lobj    = $51                   ; (3) the light, in the object's own frame
px      = $54                   ; (2) the object's place
py      = $56                   ; (2)
pz      = $58                   ; (2)
zw      = $5A                   ; (2)
rt      = $5C                   ; 51200 / z (a byte)
magl    = $5D
magh    = $5E
res     = $5F                   ; (2)
vi      = $61
bx0     = $62                   ; (2) the object's box on the screen
bx1     = $64                   ; (2)
by0     = $66
by1     = $67
sa_     = $68                   ; sines and cosines of the turn
ca_     = $69
sb_     = $6A
cb_     = $6B
sc_     = $6C
cc_     = $6D
t1_     = $6E
t2_     = $6F
lx0     = $70                   ; (2) a line from (lx0, ly0) to (lx1, ly1), color lcol
ly0     = $72
lx1     = $73                   ; (2)
ly1     = $75
ddx     = $76                   ; (2)
ady     = $78
adx     = $79
lcol    = $7A
lerr    = $7B
up      = $7C
ax0     = $7D                   ; (2) set_addr's x
sx0     = $80                   ; (2) a run from sx0 to sx1 (both drawn)
sx1     = $82                   ; (2)
scol    = $84
fvec    = $85                   ; (2) where to jump into the row of STAs
ex      = $87                   ; (2) edge walking: x
eq      = $89                   ; (2) x step a row
er      = $8B                   ;     and the remainder
ee      = $8C
edy     = $8D
eend    = $8E
dvd     = $8F                   ; (2) div16_8
dvs     = $91
sva     = $92                   ; (2) mul_sv
svb     = $94                   ; (2)
sres    = $96                   ; (3)
ssign   = $99
pp      = $9A                   ; (3)
fcol    = $9D
ftop    = $9E
fbot    = $9F
stl     = $A0                   ; (2) a time stamp, in scan lines
t0      = $A2                   ; (2)
t1      = $A4
t2      = $A6
wF      = $A8                   ; (2) this second: pictures, and scan lines spent
wE      = $AA                   ; (3)
wM      = $AD
wD      = $B0
tF      = $B3                   ; (2) this test (after its first second)
tE      = $B5                   ; (3)
tM      = $B8
tD      = $BB
tW      = $BE                   ; (2) frames
na      = $C0                   ; (3) 24-bit arithmetic
nb      = $C3                   ; (3)
nrem    = $C6                   ; (3)
mcand   = $C9                   ; (3)
mlt     = $CC                   ; (2)
pcolor  = $CE
nw      = $CF
lp_x0l  = $D0                   ; (2 each) the line list of the picture being drawn
lp_x0h  = $D2
lp_y0   = $D4
lp_x1l  = $D6
lp_x1h  = $D8
lp_y1   = $DA
wW      = $DC                   ; (2) frames this second
frozen  = $DE                   ; 1: the shapes stand still (P)
lsave   = $02                   ; (6) a long line's far end, kept while drawing its halves
sp_w    = $08                   ; (2) span's width
sa_t    = $0A                   ; set_addr's step
eside   = $0B                   ; edge: 0 into the left table, 1 the right
ekind   = $0C                   ; which of the 8 edge loops
erow    = $0D
evec    = $0E                   ; (2)
xllp    = $02                   ; (2 each, SPIN3DB) the edge tables in use (lsave's and
xlhp    = $04                   ;   sp_w's bytes: only the 6502's own long lines and runs
xrlp    = $06                   ;   use those, and SPIN3DB has the blitter draw them)
xrhp    = $08
tset    = $DC                   ; 0: XLL.., 1: XLL2..

; ---- RAM ($6000-$9AFF: above the program, below the DOS) ------------------------
SQ1L    = $6000                 ; quarter squares: i*i/4 (512 each, page-aligned)
SQ1H    = $6200
SQ2L    = $6400                 ; (i-255)^2/4
SQ2H    = $6600
PSXL    = $6800                 ; every point of the scene on the screen
PSXH    = $6900
PSY     = $6A00
FVIS    = $6B00                 ; every face: 1 = facing us
FCOL    = $6C00                 ;   and its color
ACCXL   = $6D00                 ; the turned points of one object (sums of products;
ACCXH   = $6D20                 ;   32 points at most; all in one page: the passes
ACCYL   = $6D40                 ;   patch only the low byte of the address)
ACCYH   = $6D60
ACCZL   = $6D80
ACCZH   = $6DA0
XLL     = $6F00                 ; a face's left and right edges, row by row
XLH     = $7000
XRL     = $7100
XRH     = $7200
LX0L    = $7300                 ; the lines drawn in each picture (2 pages each: one a picture)
LX0H    = $7500
LY0     = $7700
LX1L    = $7900
LX1H    = $7B00
LY1     = $7D00
O_SHAPE = $7F00                 ; the objects (16 at most)
O_HUE   = $7F10
O_R     = $7F20
O_PH    = $7F30
O_OXL   = $7F40
O_OXH   = $7F50
O_OYL   = $7F60
O_OYH   = $7F70
O_OZL   = $7F80
O_OZH   = $7F90
O_A     = $7FA0
O_B     = $7FB0
O_C     = $7FC0
O_DA    = $7FD0
O_DB    = $7FE0
O_DC    = $7FF0
O_VB    = $8000
O_FB    = $8010
O_ON    = $8020                 ; 1 = drawn this picture
O_PZL   = $8030                 ; its depth (to draw far ones first)
O_PZH   = $8040
O_ORD   = $8050                 ; the drawing order
BX0L    = $8100                 ; the boxes cleared in each picture (32 each: picture x 32)
BX0H    = $8140
BX1L    = $8180
BX1H    = $81C0
BY0     = $8200
BY1     = $8240
LCNT    = $8280                 ; (2) lines in each picture's list
BOXN    = $8282                 ; (2) boxes
PV      = $8290                 ; (16) a face's corners
r_fps   = $82A0                 ; (2 each) the results
r_could = $82A2
r_pe    = $82A4
r_pm    = $82A6
r_pd    = $82A8
pal_save = $8300                ; (512) the palette, put back when we leave
XLL2    = $8500                 ; (SPIN3DB) the second set of edge tables: the blitter
XLH2    = $8600                 ;   reads one face's while the next face's are made
XRL2    = $8700
XRH2    = $8800

.segment "LOADADDR"
        .word start
.segment "CODE"

; ============================================================================
; Start, and the main loop
; ============================================================================
start:  cld
        lda SPEED
        sta old_spd
        lda #3                  ; 25.2 MHz
        sta SPEED
        jsr copy_tables
.ifdef USE_MATH
        lda #MATH_MUL           ; the math unit: unsigned multiplies, A's high byte 0
        sta MATH_MODE
        lda #0
        sta MATH_A_HI
.endif
.ifdef USE_BLIT
        lda #0                  ; the first face's edge tables: set 0
        sta tset
        jsr set_tabs
.endif
        jsr save_palette
        jsr set_palette
        jsr text_setup
        lda #0
        sta VID_SPRITES
        sta VID_BACKDROP        ; (palette 0: black)
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_HSCROLL+1
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        sta scene
        sta hold
        sta frozen
        lda #<(BUF0 >> 9)
        sta VID_L0+LR_TILEBASE
        lda #LM_BITMAP | LD_8BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        lda #$FF
        sta padold
        lda #<t_banner
        ldx #>t_banner
        jsr ser_puts
        jsr scene_start

frame:  jsr stamp
        lda stl
        sta t0
        lda stl+1
        sta t0+1
        jsr erase
        jsr stamp
        lda stl
        sta t1
        lda stl+1
        sta t1+1
        jsr compute
        jsr stamp
        lda stl
        sta t2
        lda stl+1
        sta t2+1
        jsr draw
        jsr stamp
        ; this picture's times -> the second's sums
        ldx #t0
        ldy #t1
        jsr elapsed             ; -> A/X = t1 - t0
        ldy #wE
        jsr add24
        ldx #t1
        ldy #t2
        jsr elapsed
        ldy #wM
        jsr add24
        ldx #t2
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

; ---- The time now, in scan lines: (frame mod 64) x 525 + line ----------------------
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

; ---- A/X = (zero page Y) - (zero page X), in scan lines (the clock wraps at 64 frames) --
elapsed:
        sec
        lda 0,y
        sbc 0,x
        sta tmp
        lda 1,y
        sbc 1,x
        bcs @pos
        tax                     ; negative: the clock wrapped; + 33,600
        lda tmp
        clc
        adc #<(64 * 525)
        sta tmp
        txa
        adc #>(64 * 525)
@pos:   cmp #$20                ; more than 8192 lines (a misread at a frame's start): 0
        bcc @ok
        lda #0
        sta tmp
@ok:    tax
        lda tmp
        rts

; ---- (zero page Y, 3 bytes) += A (low) X (high) ------------------------------------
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

; ---- Wait for the blank under the picture, then show the one just drawn ----------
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
set_back:                       ; (also at a test's start)
        ldx back
        lda bufhi_t,x
        sta bufhi
        txa
        clc
        adc #>LX0L
        sta lp_x0l+1
        txa
        adc #>LX0H
        sta lp_x0h+1
        txa
        adc #>LY0
        sta lp_y0+1
        txa
        adc #>LX1L
        sta lp_x1l+1
        txa
        adc #>LX1H
        sta lp_x1h+1
        txa
        adc #>LY1
        sta lp_y1+1
        lda #0
        sta lp_x0l
        sta lp_x0h
        sta lp_y0
        sta lp_x1l
        sta lp_x1h
        sta lp_y1
        rts
tbase:  .byte <(BUF0 >> 9), <(BUF1 >> 9)
bufhi_t: .byte >(BUF0 & $FFFF), >(BUF1 & $FFFF)

; ---- After each picture: the clock, the seconds, the keys -------------------------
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
        sec
        sbc win_st
        cmp #60
        bcc @keys
        sta wW                  ; a second is over
        lda #0
        sta wW+1
        lda VID_FRAME
        sta win_st
        jsr second
@keys:  jsr keys
        rts

; ---- A second is over: show it; add it to the test's sums; next test? -----------------
second: ; the screen: this second
        lda wF
        sta st_F
        lda wF+1
        sta st_F+1
        lda wW
        sta st_W
        lda wW+1
        sta st_W+1
        ldx #2
@c:     lda wE,x
        sta st_E,x
        lda wM,x
        sta st_M,x
        lda wD,x
        sta st_D,x
        dex
        bpl @c
        jsr results
        jsr show_results
        ; the test's sums (not its first second: it starts from a clean screen)
        lda secs
        beq @skip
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
        ldx #0
        clc
        php
@s:     plp
        lda tE,x
        adc wE,x
        sta tE,x
        php
        inx
        cpx #3
        bne @s
        plp
        ldx #0
        clc
        php
@s2:    plp
        lda tM,x
        adc wM,x
        sta tM,x
        php
        inx
        cpx #3
        bne @s2
        plp
        ldx #0
        clc
        php
@s3:    plp
        lda tD,x
        adc wD,x
        sta tD,x
        php
        inx
        cpx #3
        bne @s3
        plp
@skip:  lda #0
        ldx #8
@z:     sta wF,x                ; wF, wE, wM, wD
        dex
        bpl @z
        sta wD+1
        sta wD+2
        inc secs
        lda hold
        bne @r
        lda secs
        cmp #DUR
        bcc @r
        jmp next_scene
@r:     rts

st_F    = $8400                 ; (2) the numbers results works from
st_W    = $8402
st_E    = $8404                 ; (3)
st_M    = $8407
st_D    = $840A

; ---- Keys and pads ------------------------------------------------------------------
keys:   jsr K_CHKIN
        bcc @pad
        cmp #' '
        beq @next
        cmp #'N'
        beq @next
        cmp #'n'
        beq @next
        cmp #'B'
        beq @back
        cmp #'b'
        beq @back
        cmp #'H'
        beq @hold
        cmp #'h'
        beq @hold
        cmp #'Q'
        beq @quit
        cmp #'q'
        beq @quit
        cmp #27
        beq @quit
        cmp #'P'
        beq @frz
        cmp #'p'
        beq @frz
        rts
@frz:   lda frozen
        eor #1
        sta frozen
        rts
@pad:   lda PAD1
        ora PAD2
        tax
        eor padold              ; pressed since last time
        stx padold
        and padold
        beq @r
        lsr                     ; bit 0 SELECT
        bcs @quit
        lsr
        lsr
        lsr                     ; bit 3 START
        bcs @hold
        lsr
        lsr                     ; bit 5 RIGHT
        bcs @next
        lsr
        lsr                     ; bit 7 LEFT
        bcs @back
@r:     rts
@next:  jmp next_scene
@back:  jmp prev_scene
@hold:  lda hold
        eor #1
        sta hold
        jmp show_hold
@quit:  jmp leave

next_scene:
        jsr report
        ldx scene
        inx
        cpx #NSCENES
        bcc @s
        ldx #0
@s:     stx scene
        jmp scene_start
prev_scene:
        jsr report
        ldx scene
        dex
        bpl @s
        ldx #NSCENES - 1
@s:     stx scene
        jmp scene_start

; ============================================================================
; A test begins
; ============================================================================
scene_start:
        jsr clear_buffers
        ldx scene
        lda SC_MODE,x
        sta mode
        lda SC_RSPEED,x
        sta rspeed
        lda SC_NOBJ,x
        sta nobj
        lda SC_OBJ_L,x
        sta ptr
        lda SC_OBJ_H,x
        sta ptr+1
        ; the objects: 16 bytes each -> the O_ lists
        ldx #0
@o:     ldy #0
        lda (ptr),y
        sta O_SHAPE,x
        iny
        lda (ptr),y
        sta O_HUE,x
        iny
        lda (ptr),y
        sta O_R,x
        iny
        lda (ptr),y
        sta O_PH,x
        iny
        lda (ptr),y
        sta O_OXL,x
        iny
        lda (ptr),y
        sta O_OXH,x
        iny
        lda (ptr),y
        sta O_OYL,x
        iny
        lda (ptr),y
        sta O_OYH,x
        iny
        lda (ptr),y
        sta O_OZL,x
        iny
        lda (ptr),y
        sta O_OZH,x
        iny
        lda (ptr),y
        sta O_A,x
        iny
        lda (ptr),y
        sta O_B,x
        iny
        lda (ptr),y
        sta O_C,x
        iny
        lda (ptr),y
        sta O_DA,x
        iny
        lda (ptr),y
        sta O_DB,x
        iny
        lda (ptr),y
        sta O_DC,x
        lda ptr
        clc
        adc #OBJ_BYTES
        sta ptr
        bcc @n
        inc ptr+1
@n:     inx
        cpx nobj
        bne @o
        ; where each object's points and faces go in the scene's lists
        lda #0
        sta tmp
        sta tmp2
        ldx #0
@b:     lda tmp
        sta O_VB,x
        lda tmp2
        sta O_FB,x
        ldy O_SHAPE,x
        lda tmp
        clc
        adc SH_NV,y
        sta tmp
        lda tmp2
        clc
        adc SH_NF,y
        sta tmp2
        txa
        sta O_ORD,x
        inx
        cpx nobj
        bne @b
        ; empty lists, empty sums
        lda #0
        sta LCNT
        sta LCNT+1
        sta BOXN
        sta BOXN+1
        sta secs
        ldx #wW + 1 - wF        ; wF .. tW, and wW
@z:     sta wF,x
        dex
        bpl @z
        sta wW
        sta wW+1
        lda #1
        sta back                ; draw into picture 1 while picture 0 (empty) is shown
        lda #<(BUF0 >> 9)
        sta VID_L0+LR_TILEBASE
        jsr set_back
        lda VID_FRAME
        sta last_fr
        sta win_st
        lda #1
        sta dt
        jmp dash_scene

; ============================================================================
; The math: move, turn, project every object
; ============================================================================
compute:
        ldx #0
@o:     stx obj
        ; ---- move: the ring, the turn (dt times; not while frozen)
        lda frozen
        bne @still
        ldy dt
@m:     lda O_PH,x
        clc
        adc rspeed
        sta O_PH,x
        lda O_A,x
        clc
        adc O_DA,x
        sta O_A,x
        lda O_B,x
        clc
        adc O_DB,x
        sta O_B,x
        lda O_C,x
        clc
        adc O_DC,x
        sta O_C,x
        dey
        bne @m
@still: jsr place
        jsr matrix
        lda O_SHAPE,x
        jsr load_shape
        jsr transform
        ldx obj
        lda O_ON,x
        beq @next
        jsr faces
@next:  ldx obj
        inx
        cpx nobj
        bne @o
        lda mode
        beq @r
        jsr sort
@r:     rts

; ---- The object's place: (ox + R cos ph, oy, oz + R sin ph) -------------------------
place:  ldx obj
        lda O_OYL,x
        sta py
        lda O_OYH,x
        sta py+1
        lda O_OXL,x
        sta px
        lda O_OXH,x
        sta px+1
        lda O_OZL,x
        sta pz
        lda O_OZH,x
        sta pz+1
        lda O_R,x
        beq @done
        ldy O_PH,x
        lda SINT+64,y           ; cos
        ldy O_R,x
        jsr smul8               ; R x cos: A = high, X = low
        jsr shr5                ; / 32 (R is in 4s, cos in 127ths: x 4 / 128)
        clc
        adc px
        sta px
        txa
        adc px+1
        sta px+1
        ldx obj
        ldy O_PH,x
        lda SINT,y
        ldy O_R,x
        jsr smul8
        jsr shr5
        clc
        adc pz
        sta pz
        txa
        adc pz+1
        sta pz+1
@done:  ldx obj
        lda pz
        sta O_PZL,x
        lda pz+1
        sta O_PZH,x
        rts

; (A high, X low) >> 5, arithmetic -> A = low, X = high
shr5:   stx tmp
        ldy #5
@s:     cmp #$80
        ror
        ror tmp
        dey
        bne @s
        tax
        lda tmp
        rts

; ---- The turn: a matrix from three angles (Z.Y.X) ------------------------------------
;   M00 = cb.cc   M01 = sa.sb.cc - ca.sc   M02 = ca.sb.cc + sa.sc
;   M10 = cb.sc   M11 = sa.sb.sc + ca.cc   M12 = ca.sb.sc - sa.cc
;   M20 = -sb     M21 = sa.cb              M22 = ca.cb
matrix: ldx obj
        ldy O_A,x
        lda SINT,y
        sta sa_
        lda SINT+64,y
        sta ca_
        ldy O_B,x
        lda SINT,y
        sta sb_
        lda SINT+64,y
        sta cb_
        ldy O_C,x
        lda SINT,y
        sta sc_
        lda SINT+64,y
        sta cc_
        lda #0
        sec
        sbc sb_
        sta M20
        lda sa_
        ldy cb_
        jsr mul7
        sta M21
        lda ca_
        ldy cb_
        jsr mul7
        sta M22
        lda cb_
        ldy cc_
        jsr mul7
        sta M00
        lda cb_
        ldy sc_
        jsr mul7
        sta M10
        lda sa_
        ldy sb_
        jsr mul7
        sta t1_                 ; sa.sb
        lda ca_
        ldy sb_
        jsr mul7
        sta t2_                 ; ca.sb
        lda ca_                 ; M01 = t1.cc - ca.sc
        ldy sc_
        jsr mul7
        eor #$FF
        clc
        adc #1
        sta tmp4
        lda t1_
        ldy cc_
        jsr mul7
        jsr sat_add
        sta M01
        lda sa_                 ; M02 = t2.cc + sa.sc
        ldy sc_
        jsr mul7
        sta tmp4
        lda t2_
        ldy cc_
        jsr mul7
        jsr sat_add
        sta M02
        lda ca_                 ; M11 = t1.sc + ca.cc
        ldy cc_
        jsr mul7
        sta tmp4
        lda t1_
        ldy sc_
        jsr mul7
        jsr sat_add
        sta M11
        lda sa_                 ; M12 = t2.sc - sa.cc
        ldy cc_
        jsr mul7
        eor #$FF
        clc
        adc #1
        sta tmp4
        lda t2_
        ldy sc_
        jsr mul7
        jsr sat_add
        sta M12
        ; the light in the object's frame: lobj_j = sum_i M_ij L_i (solid only)
        lda mode
        beq @r
        ldx #0
@l:     stx tmp3
        lda mat,x
        ldy #LIGHTX
        jsr mul7s               ; -> 16-bit sum in t_lo/t_hi (first term)
        ldx tmp3
        lda mat+3,x
        ldy #LIGHTY
        jsr mul7a
        ldx tmp3
        lda mat+6,x
        ldy #LIGHTZ
        jsr mul7a
        lda t_lo                ; >> 7
        asl
        lda t_hi
        rol
        ldx tmp3
        sta lobj,x
        inx
        cpx #3
        bne @l
@r:     ldx obj
        rts

mul7s:  jsr smul8               ; t = A x Y
        stx t_lo
        sta t_hi
        rts
mul7a:  jsr smul8               ; t += A x Y
        sta tmp
        txa
        clc
        adc t_lo
        sta t_lo
        lda tmp
        adc t_hi
        sta t_hi
        rts

; A + tmp4, held within -127..127
sat_add:
        clc
        adc tmp4
        bvc @ok
        bmi @pos                ; overflowed: the true sum had the other sign
        lda #$81
        rts
@pos:   lda #$7F
        rts
@ok:    cmp #$80
        bne @r
        lda #$81
@r:     rts

; (A x Y) >> 7, both -127..127 (1.0 = 127)
mul7:   jsr smul8
        sta tmp
        txa
        asl
        lda tmp
        rol
        rts

.ifdef USE_MATH
; ---- Multiply on the math unit ($D300): unsigned A x Y -> A = high, X = low -----------
; (MATH_A_HI and MATH_MODE stay 0: set at the start. The read waits for the answer.)
umul8:  sta MATH_A_LO
        sty MATH_B_LO
        lda #0
        sta MATH_B_HI           ; go
        ldx MATH_R0
        lda MATH_R1
        rts
.else
; ---- Multiply: unsigned A x Y -> A = high, X = low (quarter squares) --------------
;   a.y = (a+y)^2/4 - (a-y)^2/4: two table look-ups and a subtraction.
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
.endif

; signed A x Y -> A = high, X = low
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

; ---- The shape's lists -> zero page pointers ------------------------------------
load_shape:
        tay
        lda SH_NV,y
        sta nv
        lda SH_NF,y
        sta nf
        lda SH_NE,y
        sta ne
.macro SHP field, zp
        lda .ident(.concat("SH_", field, "_L")),y
        sta zp
        lda .ident(.concat("SH_", field, "_H")),y
        sta zp+1
.endmacro
        SHP "VX", vx_p
        SHP "VY", vy_p
        SHP "VZ", vz_p
        SHP "NX", nx_p
        SHP "NY", ny_p
        SHP "NZ", nz_p
        SHP "FOFF", foff_p
        SHP "FIDX", fidx_p
        SHP "E0", e0_p
        SHP "E1", e1_p
        SHP "EF0", ef0_p
        SHP "EF1", ef1_p
        ldx obj
        lda O_VB,x
        sta vb
        lda O_FB,x
        sta fb
        rts

.ifdef USE_MATH
; ---- Turn every point on the math unit: each turned coordinate is a sum of three
; products (a row of the matrix times the point), added up by the unit itself
; (multiply-accumulate): three pairs in, one answer out.
mhi     = $82B0                 ; (9) the matrix entries' high bytes (signs)
.macro TERM k, src
        lda mat+k
        sta MATH_A_LO
        lda mhi+k
        sta MATH_A_HI
        lda (src),y
        sta MATH_B_LO
        and #$80                ; (the high byte: the sign)
        beq :+
        lda #$FF
:       sta MATH_B_HI           ; go: RESULT += m x v
.endmacro
.macro ROW k, accl, acch
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE           ; (clears RESULT)
        TERM k, vx_p
        TERM k+1, vy_p
        TERM k+2, vz_p
        lda MATH_R0
        sta accl,y
        lda MATH_R1
        sta acch,y
.endmacro
transform:
        ldx #8
@sx:    lda mat,x
        and #$80
        beq @p
        lda #$FF
@p:     sta mhi,x
        dex
        bpl @sx
        ldy #0
@v:     ROW 0, ACCXL, ACCXH
        ROW 3, ACCYL, ACCYH
        ROW 6, ACCZL, ACCZH
        iny
        cpy nv
        beq @done
        jmp @v
@done:  lda #MATH_MUL           ; (back to plain multiplies for umul8)
        sta MATH_MODE
        lda #0
        sta MATH_A_HI
        jmp project
.else
; ---- Turn every point (9 passes: one a matrix entry), then project it --------------
transform:
        ldx nv
        dex
        lda #0
@z:     sta ACCXL,x
        sta ACCXH,x
        sta ACCYL,x
        sta ACCYH,x
        sta ACCZL,x
        sta ACCZH,x
        dex
        bpl @z
        lda #0                  ; row i, column j: ACC_i += M_ij x V_j
        sta tmp3
@pass:  ldx tmp3
        lda mat,x
        beq @skip
        jsr pass
@skip:  inc tmp3
        lda tmp3
        cmp #9
        bne @pass
        jmp project
.endif

; One pass: ACC[row] += m x V[col] for every point. tmp3 = row x 3 + col.
pass:   ldx tmp3
        ldy pass_col,x          ; the column: which list of the shape (x, y, z)
        lda vx_p,y
        sta pa_src+1
        sta ps_src+1
        lda vx_p+1,y
        sta pa_src+2
        sta ps_src+2
        ldy pass_row,x          ; the row: which sums
        lda acc_lo,y
        sta pa_dl1+1
        sta pa_dl2+1
        sta ps_dl1+1
        sta ps_dl2+1
        lda acc_hi,y
        sta pa_dh1+1
        sta pa_dh2+1
        sta ps_dh1+1
        sta ps_dh2+1
        lda mat,x
        bmi @neg
        sta mabs
        jsr patch_m
        ldx nv
        dex
        jmp pa_loop
@neg:   eor #$FF
        clc
        adc #1
        sta mabs
        jsr patch_m
        ldx nv
        dex
        jmp ps_loop
pass_col: .byte 0, 2, 4, 0, 2, 4, 0, 2, 4
pass_row: .byte 0, 0, 0, 1, 1, 1, 2, 2, 2
acc_lo: .byte <ACCXL, <ACCYL, <ACCZL
acc_hi: .byte <ACCXH, <ACCYH, <ACCZH

patch_m:                        ; the quarter-squares look-ups for |m|
        sta pa_m1+1
        sta pa_m3+1
        sta ps_m1+1
        sta ps_m3+1
        eor #$FF
        sta pa_m2+1
        sta pa_m4+1
        sta ps_m2+1
        sta ps_m4+1
        rts

; ACC += |m| x v (m >= 0). v is signed: |m| x (v + 256) - 256 |m| when v < 0.
pa_loop:
pa_src: ldy $FFFF,x
        sec
pa_m1:  lda SQ1L,y
pa_m2:  sbc SQ2L,y
        sta t_lo
pa_m3:  lda SQ1H,y
pa_m4:  sbc SQ2H,y
        cpy #$80
        bcc @p
        sbc mabs
@p:     sta t_hi
        clc
        lda t_lo
pa_dl1: adc ACCXL,x
pa_dl2: sta ACCXL,x
        lda t_hi
pa_dh1: adc ACCXH,x
pa_dh2: sta ACCXH,x
        dex
        bpl pa_loop
        rts

; ACC -= |m| x v (m < 0)
ps_loop:
ps_src: ldy $FFFF,x
        sec
ps_m1:  lda SQ1L,y
ps_m2:  sbc SQ2L,y
        sta t_lo
ps_m3:  lda SQ1H,y
ps_m4:  sbc SQ2H,y
        cpy #$80
        bcc @p
        sbc mabs
@p:     sta t_hi
        sec
ps_dl1: lda ACCXL,x
        sbc t_lo
ps_dl2: sta ACCXL,x
ps_dh1: lda ACCXH,x
        sbc t_hi
ps_dh2: sta ACCXH,x
        dex
        bpl ps_loop
        rts

; ---- Perspective: screen x = 160 + x.rt/256, y = 88 - y.rt/256, rt = 51200/z ------
; An object with any point too near, too far or off the picture isn't drawn.
project:
        lda #<320
        sta bx0
        lda #>320
        sta bx0+1
        lda #0
        sta bx1
        sta bx1+1
        sta by1
        lda #255
        sta by0
        ldx #0
@v:     stx vi
        ; z
        lda ACCZL,x
        asl
        lda ACCZH,x
        rol
        ldy #0
        cmp #$80
        bcc @zp
        dey
@zp:    clc
        adc pz
        sta zw
        tya
        adc pz+1
        sta zw+1
        bmi @xo
        cmp #4
        bcs @xo
        cmp #0
        bne @zok
        lda zw
        cmp #ZNEAR
        bcc @xo
@zok:   lda zw+1
        lsr                     ; bit 8 of z/2 -> A bit 0, z bit 8 -> carry
        sta tmp
        lda zw
        ror
        tay
        lda tmp
        bne @rhi
        lda RT0,y
        jmp @rg
@rhi:   lda RT1,y
@rg:    sta rt
        ; x
        ldx vi
        lda ACCXL,x
        asl
        lda ACCXH,x
        rol
        ldy px
        sty tmp
        ldy px+1
        jsr scaled              ; -> res = |x + px| x rt / 256, C = negative
        ldx vi
        ldy vb
        bcs @xneg
        clc
        lda #160
        adc res
        sta tmp
        lda #0
        adc res+1
        jmp @xs
@xo:    jmp @out
@xneg:  sec
        lda #160
        sbc res
        sta tmp
        lda #0
        sbc res+1
        bmi @xo
@xs:    cmp #>320               ; 0..319
        bcc @xok
        bne @xo
        lda tmp
        cmp #<320
        bcs @xo
        lda #>320
@xok:   sta tmp2
        txa
        clc
        adc vb
        tay                     ; Y = the point's place in the scene's lists
        lda tmp
        sta PSXL,y
        lda tmp2
        sta PSXH,y
        ; the box: x
        lda tmp
        cmp bx0
        lda tmp2
        sbc bx0+1
        bcs @nx0
        lda tmp
        sta bx0
        lda tmp2
        sta bx0+1
@nx0:   lda bx1
        cmp tmp
        lda bx1+1
        sbc tmp2
        bcs @nx1
        lda tmp
        sta bx1
        lda tmp2
        sta bx1+1
@nx1:   ; y
        lda ACCYL,x
        asl
        lda ACCYH,x
        rol
        ldy py
        sty tmp
        ldy py+1
        jsr scaled
        bcs @yneg
        sec                     ; up: 88 - res
        lda #88
        sbc res
        tay
        lda #0
        sbc res+1
        bne @out2
        jmp @ys
@yneg:  clc
        lda #88
        adc res
        tay
        lda #0
        adc res+1
        bne @out2
@ys:    cpy #VIEW_H
        bcs @out2
        tya
        pha
        lda vi
        clc
        adc vb
        tax
        pla
        sta PSY,x
        cmp by0
        bcs @ny0
        sta by0
@ny0:   cmp by1
        bcc @ny1
        sta by1
@ny1:   ldx vi
        inx
        cpx nv
        beq @done
        jmp @v
@out2:
@out:   ldx obj
        lda #0
        sta O_ON,x
        rts
@done:  ldx obj
        lda #1
        sta O_ON,x
        lda mode
        beq @r
        ; solid: remember the box, to clear it from this picture next time round
        ldx back
        lda BOXN,x
        cmp #32
        bcs @r
        inc BOXN,x
        sta tmp
        txa
        asl
        asl
        asl
        asl
        asl                     ; picture x 32
        ora tmp
        tay
        lda bx0
        sta BX0L,y
        lda bx0+1
        sta BX0H,y
        lda bx1
        sta BX1L,y
        lda bx1+1
        sta BX1H,y
        lda by0
        sta BY0,y
        lda by1
        sta BY1,y
@r:     rts

; res = |A (signed, sign-extended) + Y:tmp| x rt / 256; C = 1 if the sum was negative
scaled: ldx #0
        cmp #$80
        bcc @p
        dex
@p:     clc
        adc tmp
        sta magl
        txa
        sty tmp2
        adc tmp2
        sta magh
        php                     ; (N: the sign)
        bpl @abs
        lda #0
        sec
        sbc magl
        sta magl
        lda #0
        sbc magh
        sta magh
@abs:   lda magl
        ldy rt
        jsr umul8
        sta res
        lda #0
        sta res+1
        ldx magh
        beq @d
@a:     clc
        lda res
        adc rt
        sta res
        bcc @n
        inc res+1
@n:     dex
        bne @a
@d:     plp
        bmi @neg
        clc
        rts
@neg:   sec
        rts

; ---- Which faces point at us (and, solid, how much light each one gets) ----------
; A face's first three corners go clockwise on the screen when it faces us:
;   (x1-x0)(y2-y0) - (y1-y0)(x2-x0) > 0   (y down)
faces:  ldy #0
@f:     sty tmp3
        lda (foff_p),y
        tay
        iny                     ; (skip the count)
        lda (fidx_p),y
        clc
        adc vb
        sta tmp                 ; corner 0
        iny
        lda (fidx_p),y
        clc
        adc vb
        sta tmp2                ; corner 1
        iny
        lda (fidx_p),y
        clc
        adc vb
        tay                     ; corner 2
        ldx tmp
        ; sva = x2 - x0, svb = y1 - y0  -> P
        sec
        lda PSXL,y
        sbc PSXL,x
        sta sva
        lda PSXH,y
        sbc PSXH,x
        sta sva+1
        sty tmp4
        ldy tmp2
        sec
        lda PSY,y
        sbc PSY,x
        sta svb
        lda #0
        sbc #0
        sta svb+1
        jsr mul_sv              ; (y1-y0)(x2-x0)
        lda sres
        sta pp
        lda sres+1
        sta pp+1
        lda sres+2
        sta pp+2
        ldx tmp
        ldy tmp2
        sec
        lda PSXL,y
        sbc PSXL,x
        sta sva
        lda PSXH,y
        sbc PSXH,x
        sta sva+1
        ldy tmp4
        sec
        lda PSY,y
        sbc PSY,x
        sta svb
        lda #0
        sbc #0
        sta svb+1
        jsr mul_sv              ; (x1-x0)(y2-y0)
        sec
        lda sres
        sbc pp
        sta pp
        lda sres+1
        sbc pp+1
        sta pp+1
        lda sres+2
        sbc pp+2
        bmi @hid
        ora pp
        ora pp+1
        beq @hid
        lda #1
        bne @put
@hid:   lda #0
@put:   pha
        lda tmp3
        clc
        adc fb
        tax
        pla
        sta FVIS,x
        beq @nxt
        lda mode
        beq @nxt
        ; light: n . lobj / 128, 0..15 shades (at least 3)
        ldy tmp3
        lda (nx_p),y
        ldy lobj
        jsr mul7s
        ldy tmp3
        lda (ny_p),y
        ldy lobj+1
        jsr mul7a
        ldy tmp3
        lda (nz_p),y
        ldy lobj+2
        jsr mul7a
        lda t_hi                ; (sum / 128) / 8: 0..15
        bmi @dark
        lsr
        lsr
        cmp #3
        bcs @lit
@dark:  lda #3
@lit:   cmp #16
        bcc @sh
        lda #15
@sh:    sta tmp
        ldx obj
        lda O_HUE,x
        asl
        asl
        asl
        asl
        clc
        adc #PAL_FIRST
        adc tmp
        pha
        lda tmp3
        clc
        adc fb
        tax
        pla
        sta FCOL,x
@nxt:   ldy tmp3
        iny
        cpy nf
        beq @r
        jmp @f
@r:     rts

; sres (24 bits, signed) = sva (16, |x| < 512) x svb (16, |y| < 256)
mul_sv: lda sva+1
        eor svb+1
        sta ssign
        lda sva+1
        bpl @a
        lda #0
        sec
        sbc sva
        sta sva
        lda #0
        sbc sva+1
        sta sva+1
@a:     lda svb+1
        bpl @b
        lda #0
        sec
        sbc svb
        sta svb
@b:     lda sva
        ldy svb
        jsr umul8
        stx sres
        sta sres+1
        lda #0
        sta sres+2
        lda sva+1               ; x 256 more, if |x| >= 256
        beq @s
        clc
        lda sres+1
        adc svb
        sta sres+1
        bcc @s
        inc sres+2
@s:     lda ssign
        bpl @r
        lda #0
        sec
        sbc sres
        sta sres
        lda #0
        sbc sres+1
        sta sres+1
        lda #0
        sbc sres+2
        sta sres+2
@r:     rts

; ---- Solid: draw the far objects first (a few objects: insertion sort) ------------
sort:   ldx #1
@i:     cpx nobj
        bcs @r
        lda O_ORD,x
        sta tmp                 ; the one to insert
        txa
        tay                     ; Y: where it would go
@j:     cpy #0
        beq @put
        lda O_ORD-1,y
        sta tmp2
        ; is O_ORD[y] nearer than tmp? then tmp goes before it
        stx tmp4
        ldx tmp2
        lda O_PZL,x
        sta ptr
        lda O_PZH,x
        sta ptr+1
        ldx tmp
        lda O_PZL,x
        cmp ptr
        lda O_PZH,x
        sbc ptr+1
        ldx tmp4
        bcc @put                ; tmp is nearer (smaller z): stays after it
        lda tmp2
        sta O_ORD,y
        dey
        jmp @j
@put:   lda tmp
        sta O_ORD,y
        inx
        jmp @i
@r:     rts

; ============================================================================
; Drawing
; ============================================================================
.ifdef USE_BLIT
draw:   jsr draw_any
        jmp blt_wait            ; the picture is complete when the blitter is done
draw_any:
.else
draw:
.endif
        lda mode
        beq @wire
        jmp draw_solid
@wire:
        ; ---- wireframe: the edges of faces that face us
        ldx #0
@o:     stx obj
        lda O_ON,x
        bne @on
        jmp @next
@on:    lda O_HUE,x
        asl
        asl
        asl
        asl
        clc
        adc #PAL_FIRST + 15
        sta lcol
        lda O_SHAPE,x
        jsr load_shape
        ldy #0
@e:     sty tmp3
        lda (ef0_p),y
        clc
        adc fb
        tax
        lda FVIS,x
        bne @draw
        lda (ef1_p),y
        clc
        adc fb
        tax
        lda FVIS,x
        beq @skip
@draw:  lda (e0_p),y
        clc
        adc vb
        tax
        lda PSXL,x
        sta lx0
        lda PSXH,x
        sta lx0+1
        lda PSY,x
        sta ly0
        lda (e1_p),y
        clc
        adc vb
        tax
        lda PSXL,x
        sta lx1
        lda PSXH,x
        sta lx1+1
        lda PSY,x
        sta ly1
        ; remember it (to wipe it next time round); no room: don't draw it
        ldx back
        ldy LCNT,x
        cpy #MAXLINES
        bcs @skip
        inc LCNT,x
        lda lx0
        sta (lp_x0l),y
        lda lx0+1
        sta (lp_x0h),y
        lda ly0
        sta (lp_y0),y
        lda lx1
        sta (lp_x1l),y
        lda lx1+1
        sta (lp_x1h),y
        lda ly1
        sta (lp_y1),y
        jsr line
@skip:  ldy tmp3
        iny
        cpy ne
        bne @e
@next:  ldx obj
        inx
        cpx nobj
        beq @end
        jmp @o
@end:   rts

draw_solid:
        lda #0
        sta vi
@o:     ldy vi
        ldx O_ORD,y
        stx obj
        lda O_ON,x
        beq @next
        lda O_SHAPE,x
        jsr load_shape
        ldy #0
@f:     sty tmp3
        tya
        clc
        adc fb
        tax
        lda FVIS,x
        beq @skip
        lda FCOL,x
        sta fcol
        jsr fill_face
@skip:  ldy tmp3
        iny
        cpy nf
        bne @f
@next:  inc vi
        lda vi
        cmp nobj
        bne @o
        rts

; ---- Wipe the picture we are about to draw into (it was drawn two pictures ago) ----
erase:  ldx back
        lda mode
        bne erase_boxes
        lda LCNT,x
        beq @r
        sta tmp4
        lda #0
        sta LCNT,x
        sta lcol
        ldy #0
@l:     sty tmp3
        lda (lp_x0l),y
        sta lx0
        lda (lp_x0h),y
        sta lx0+1
        lda (lp_y0),y
        sta ly0
        lda (lp_x1l),y
        sta lx1
        lda (lp_x1h),y
        sta lx1+1
        lda (lp_y1),y
        sta ly1
        jsr line
        ldy tmp3
        iny
        cpy tmp4
        bne @l
@r:     rts

erase_boxes:
        lda BOXN,x
        bne @any
        rts
@any:   sta tmp4
        lda #0
        sta BOXN,x
        txa
        asl
        asl
        asl
        asl
        asl
        sta tmp3                ; picture x 32: the first box
        clc
        adc tmp4
        sta tmp4                ; one past the last
.ifdef USE_BLIT
        lda #1                  ; each box: one FILL job of black
        sta BLT_DSTEP
        lda #0
        sta BLT_DSTEP+1
        sta BLT_VALUE
        sta BLT_HEIGHT+1
        lda #BM_FILL
        sta BLT_MODE
        lda #<320
        sta BLT_DROW
        lda #>320
        sta BLT_DROW+1
@bb:    ldx tmp3
        ldy BY0,x
        clc
        lda YLO,y
        adc BX0L,x
        sta BLT_DST
        lda YHI,y
        adc BX0H,x
        adc bufhi
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        sec                     ; width: x1 - x0 + 1
        lda BX1L,x
        sbc BX0L,x
        sta tmp
        lda BX1H,x
        sbc BX0H,x
        sta tmp2
        inc tmp
        bne @w1
        inc tmp2
@w1:    lda tmp
        sta BLT_WIDTH
        lda tmp2
        sta BLT_WIDTH+1
        sec                     ; height: y1 - y0 + 1
        lda BY1,x
        sbc BY0,x
        clc
        adc #1
        sta BLT_HEIGHT
        sta BLT_GO
        inc tmp3
        lda tmp3
        cmp tmp4
        bne @bb
        rts
.endif
@b:     ldx tmp3
        lda BX0L,x
        sta sx0
        lda BX0H,x
        sta sx0+1
        lda BY1,x
        sta tmp2
        sec                     ; the width (the same on every row)
        lda BX1L,x
        sbc sx0
        tay
        lda BX1H,x
        sbc sx0+1
        bne @wide
        lda FV_L,y
        sta fvec
        lda FV_H,y
        sta fvec+1
        jmp @rows
@wide:  lda FV2_L,y
        sta fvec
        lda FV2_H,y
        sta fvec+1
@rows:  ldy BY0,x
@row:   clc
        lda YLO,y
        adc sx0
        sta VID_ADDR_L
        lda YHI,y
        adc sx0+1
        adc bufhi
        sta VID_ADDR_M
        lda #STEP1
        adc #0
        sta VID_ADDR_H
        lda #0
        jsr jump_fvec
        cpy tmp2
        iny
        bcc @row
        inc tmp3
        lda tmp3
        cmp tmp4
        bne @b
@r:     rts

; ---- Port 0 at pixel (ax0, row Y) of the picture being drawn; A = the step -------
set_addr:
        sta sa_t
        clc
        lda YLO,y
        adc ax0
        sta VID_ADDR_L
        lda YHI,y
        adc ax0+1
        adc bufhi               ; (no carry before: row x 320 + x < 65,536)
        sta VID_ADDR_M
        lda sa_t
        adc #0                  ; the carry is address bit 16
        sta VID_ADDR_H
        rts

; ---- A line from (lx0, ly0) to (lx1, ly1) in lcol -----------------------------------
.ifdef USE_BLIT
; One LINE job for the blitter: the same Bresenham steps as the 6502's lines below
; (left to right if flat, downwards if steep; the error starts at half the length).
line:   sec
        lda lx1
        sbc lx0
        sta ddx
        lda lx1+1
        sbc lx0+1
        sta ddx+1
        bpl @r2                 ; left to right
        jsr swap_ends
        jsr neg_ddx
@r2:    lda #0
        sta up
        sec
        lda ly1
        sbc ly0
        bcs @dn
        eor #$FF
        adc #1
        inc up
@dn:    sta ady
        lda ddx+1
        bne @xm
        lda ddx
        cmp ady
        bcs @xm
        jmp @ym
        ; flat: along +1, sideways a row down (or up)
@xm:    ldy ly0
        jsr blt_at
        lda #1
        sta BLT_DSTEP
        lda #0
        sta BLT_DSTEP+1
        ldx #<320
        ldy #>320
        lda up
        beq @xs
        ldx #<(-320)
        ldy #>(-320)
@xs:    stx BLT_DROW
        sty BLT_DROW+1
        lda ddx
        sta BLT_EMAJ
        lda ddx+1
        sta BLT_EMAJ+1
        lsr
        sta BLT_ERR+1
        lda ddx
        ror
        sta BLT_ERR             ; dx / 2
        lda ady
        sta BLT_EMIN
        lda #0
        sta BLT_EMIN+1
        clc
        lda ddx
        adc #1
        sta BLT_WIDTH
        lda ddx+1
        adc #0
        sta BLT_WIDTH+1         ; dx + 1 pixels
        jmp @go
        ; steep: downwards (+320), a pixel sideways now and then
@ym:    lda up
        beq @down
        jsr swap_ends           ; make it go down
        jsr neg_ddx
@down:  ldx #1                  ; sideways +1 ($0001) ...
        ldy #0
        lda ddx+1
        bpl @p
        jsr neg_ddx             ; ... or, going left: |dx|, sideways -1 ($FFFF)
        ldx #$FF
        ldy #$FF
@p:     stx BLT_DROW
        sty BLT_DROW+1
        ldy ly0
        jsr blt_at
        lda #<320
        sta BLT_DSTEP
        lda #>320
        sta BLT_DSTEP+1
        lda ady
        sta BLT_EMAJ
        lsr
        sta BLT_ERR             ; dy / 2
        lda ddx
        sta BLT_EMIN
        lda #0
        sta BLT_EMAJ+1
        sta BLT_ERR+1
        sta BLT_EMIN+1
        sta BLT_WIDTH+1
        ldx ady
        inx
        stx BLT_WIDTH           ; dy + 1 pixels
@go:    lda lcol
        sta BLT_VALUE
        lda #BM_LINE
        sta BLT_MODE
        sta BLT_GO
        rts
neg_ddx:
        lda #0
        sec
        sbc ddx
        sta ddx
        lda #0
        sbc ddx+1
        sta ddx+1
        rts
; BLT_DST = pixel (lx0, row Y) of the picture being drawn
blt_at: clc
        lda YLO,y
        adc lx0
        sta BLT_DST
        lda YHI,y
        adc lx0+1
        adc bufhi               ; (no carry before: row x 320 + x < 65,536)
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        rts
; the edge tables for the next face: set tset (pointers to page 0 of each table)
set_tabs:
        lda #0
        sta xllp
        sta xlhp
        sta xrlp
        sta xrhp
        ldx tset
        lda tab_l,x
        sta xllp+1
        clc
        adc #1
        sta xlhp+1
        adc #1
        sta xrlp+1
        adc #1
        sta xrhp+1
        rts
tab_l:  .byte >XLL, >XLL2
; wait until the blitter has finished (the picture is complete)
blt_wait:
@w:     bit BLT_STATUS
        bmi @w
        rts
.else
; Bresenham, with the port walking along the line by itself (step 1 or 320):
; only a step sideways needs the address changed.
line:   sec
        lda lx1
        sbc lx0
        sta ddx
        lda lx1+1
        sbc lx0+1
        sta ddx+1
        bpl @r2                 ; draw it left to right
        jsr swap_ends
        lda #0
        sec
        sbc ddx
        sta ddx
        lda #0
        sbc ddx+1
        sta ddx+1
@r2:    lda #0
        sta up
        sec
        lda ly1
        sbc ly0
        bcs @dn
        eor #$FF
        adc #1                  ; (C = 0: + 1)
        inc up
@dn:    sta ady
        lda ddx+1
        bne @long               ; 256 or more across: two halves
        lda ddx
        cmp ady
        bcs xmajor
        jmp ymajor
@long:  jmp line_long
.endif

swap_ends:
        ldx lx0
        ldy lx1
        stx lx1
        sty lx0
        ldx lx0+1
        ldy lx1+1
        stx lx1+1
        sty lx0+1
        ldx ly0
        ldy ly1
        stx ly1
        sty ly0
        rts

; Flatter than steep: x goes 0..dx, step 1; a row up or down now and then.
xmajor: lda lx0
        sta ax0
        lda lx0+1
        sta ax0+1
        ldy ly0
        lda #STEP1
        jsr set_addr
        ldx lcol
        ldy ddx
        iny                     ; dx + 1 pixels (0 = 256)
        lda up
        bne @u
        lda ddx                 ; err = dx / 2
        lsr
        sec
        jmp xmd_lp
@u:     lda ddx
        lsr
        sec
        jmp xmu_lp

xmd_lp: stx VID_DATA
        sbc ady
        bcc xmd_st
xmd_nx: dey
        bne xmd_lp
        rts
xmd_st: adc ddx                 ; err += dx (C = 1 after)
        sta lerr
        lda VID_ADDR_L          ; one row down: + 320
        adc #<(320 - 1)
        sta VID_ADDR_L
        lda VID_ADDR_M
        adc #>(320 - 1)
        sta VID_ADDR_M
        bcc @nb
        lda VID_ADDR_H
        adc #0
        sta VID_ADDR_H
@nb:    lda lerr
        sec
        bcs xmd_nx

xmu_lp: stx VID_DATA
        sbc ady
        bcc xmu_st
xmu_nx: dey
        bne xmu_lp
        rts
xmu_st: adc ddx
        sta lerr
        lda VID_ADDR_L          ; one row up: - 320 (C = 1)
        sbc #<320
        sta VID_ADDR_L
        lda VID_ADDR_M
        sbc #>320
        sta VID_ADDR_M
        bcs @nb
        lda VID_ADDR_H
        sbc #0
        sta VID_ADDR_H
@nb:    lda lerr
        sec
        bcs xmu_nx

; Steeper than flat: draw it downwards with step 320; a pixel sideways now and then.
ymajor: lda up
        beq @down
        jsr swap_ends           ; make it go down (now it goes right to left)
        lda #0
        sec
        sbc ddx
        sta ddx
        lda #0
        sbc ddx+1
        sta ddx+1
@down:  lda ddx+1
        sta up                  ; (now: 0 = going right, $FF = left)
        bpl @p
        lda #0
        sec
        sbc ddx
        jmp @a
@p:     lda ddx
@a:     sta adx
        lda lx0
        sta ax0
        lda lx0+1
        sta ax0+1
        ldy ly0
        lda #STEP320
        jsr set_addr
        ldx lcol
        ldy ady
        iny
        lda ady
        lsr
        sec
        bit up
        bmi yml_lp
        jmp ymr_lp

ymr_lp: stx VID_DATA
        sbc adx
        bcc ymr_st
ymr_nx: dey
        bne ymr_lp
        rts
ymr_st: adc ady
        sta lerr
        lda VID_ADDR_L          ; one pixel right (C = 1: + 1)
        adc #0
        sta VID_ADDR_L
        bcc @nb
        lda VID_ADDR_M
        adc #0
        sta VID_ADDR_M
        bcc @nb
        lda VID_ADDR_H
        adc #0
        sta VID_ADDR_H
@nb:    lda lerr
        sec
        bcs ymr_nx

yml_lp: stx VID_DATA
        sbc adx
        bcc yml_st
yml_nx: dey
        bne yml_lp
        rts
yml_st: adc ady
        sta lerr
        lda VID_ADDR_L          ; one pixel left (C = 1: - 1)
        sbc #1
        sta VID_ADDR_L
        bcs @nb
        lda VID_ADDR_M
        sbc #0
        sta VID_ADDR_M
        bcs @nb
        lda VID_ADDR_H
        sbc #0
        sta VID_ADDR_H
@nb:    lda lerr
        sec
        bcs yml_nx

; A line 256 or more pixels across: two halves (each under 256), meeting in the middle.
line_long:
        lda lx1                 ; keep the far end
        sta lsave
        lda lx1+1
        sta lsave+1
        lda ly1
        sta lsave+2
        clc                     ; the middle
        lda lx0
        adc lx1
        sta lx1
        lda lx0+1
        adc lx1+1
        lsr
        sta lx1+1
        ror lx1
        lda ly0
        clc
        adc ly1
        ror
        sta ly1
        lda lx1                 ; (the middle is the second half's start)
        sta lsave+3
        lda lx1+1
        sta lsave+4
        lda ly1
        sta lsave+5
        jsr line
        lda lsave+3
        sta lx0
        lda lsave+4
        sta lx0+1
        lda lsave+5
        sta ly0
        lda lsave
        sta lx1
        lda lsave+1
        sta lx1+1
        lda lsave+2
        sta ly1
        jmp line

; ---- A run of pixels: row Y, from sx0 to sx1 (both drawn), color A --------------------
span:   sta scol
        sec
        lda sx1
        sbc sx0
        sta sp_w
        lda sx1+1
        sbc sx0+1
        bmi @r                  ; (nothing)
        sta sp_w+1
        inc sp_w                ; width = sx1 - sx0 + 1
        bne @w
        inc sp_w+1
@w:     lda sp_w                ; jump in at fill_end - 3 x width
        asl
        sta fvec
        lda sp_w+1
        rol
        sta fvec+1
        clc
        lda fvec
        adc sp_w
        sta fvec
        lda fvec+1
        adc sp_w+1
        sta fvec+1
        sec
        lda #<fill_end
        sbc fvec
        sta fvec
        lda #>fill_end
        sbc fvec+1
        sta fvec+1
        lda sx0
        sta ax0
        lda sx0+1
        sta ax0+1
        lda #STEP1
        jsr set_addr
        lda scol
        jmp (fvec)
@r:     rts

; ---- A face: its left and right edges row by row, then a run per row ---------------
; The corners go clockwise on the screen: an edge going down is on the right,
; going up on the left.
fill_face:
        ldx tmp3                ; (the face, in this shape)
        txa
        tay
        lda (foff_p),y
        tay
        lda (fidx_p),y          ; the number of corners
        sta tmp4
        ldx #0
@c:     iny
        lda (fidx_p),y
        clc
        adc vb
        sta PV,x
        inx
        cpx tmp4
        bne @c
        lda PV                  ; close the ring
        sta PV,x
        lda #255
        sta ftop
        lda #0
        sta fbot
        ldx #0
@e:     stx tmp2
        ldy PV,x                ; from a ...
        lda PV+1,x
        tax                     ; ... to b
        lda PSY,y
        cmp PSY,x
        beq @n                  ; flat: nothing to add
        bcc @dn
        lda #0                  ; going up (b is higher): the left edge, walked from b down to a
        sta eside
        stx tmp                 ; top = b, bottom = a
        sty ptr
        jmp @walk
@dn:    lda #1                  ; going down: the right edge, from a down to b
        sta eside
        sty tmp                 ; top = a, bottom = b
        stx ptr
@walk:  jsr edge
@n:     ldx tmp2
        inx
        cpx tmp4
        bne @e
.ifdef USE_BLIT
        ; the runs: one SPANS job (the blitter reads this face's tables), then the
        ; other set of tables for the next face
        lda ftop
        cmp fbot
        beq @b1
        bcs @bn
@b1:    ldy ftop
        clc
        lda YLO,y               ; the first row's start (x = 0)
        sta BLT_DST
        lda YHI,y
        adc bufhi
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        sta BLT_SRC             ; the tables: row ftop of this set (page-aligned)
        sty BLT_SRC+1
        lda xllp+1
        sta BLT_SRC+2
        sec
        lda fbot
        sbc ftop
        clc
        adc #1
        sta BLT_HEIGHT
        lda #0
        sta BLT_HEIGHT+1
        sta BLT_WIDTH+1
        sta BLT_DSTEP+1
        lda #1
        sta BLT_WIDTH           ; (any but 0)
        sta BLT_DSTEP
        lda #<320
        sta BLT_DROW
        lda #>320
        sta BLT_DROW+1
        lda fcol
        sta BLT_VALUE
        lda #BM_SPANS
        sta BLT_MODE
        sta BLT_GO
@bn:    lda tset
        eor #1
        sta tset
        jmp set_tabs
.else
        ; the runs: one a row, the port pointed at its left end, then a jump
        ; into the row of STAs (where to jump: a table, by the run's width)
        lda ftop
        cmp fbot
        beq @one
        bcs @r
@one:   ldy ftop
@row:   sec
        lda XRL,y
        sbc XLL,y
        tax                     ; width - 1
        lda XRH,y
        sbc XLH,y
        bmi @skip               ; (nothing on this row)
        bne @wide
        lda FV_L,x
        sta fvec
        lda FV_H,x
        sta fvec+1
@go:    clc
        lda YLO,y
        adc XLL,y
        sta VID_ADDR_L
        lda YHI,y
        adc XLH,y
        adc bufhi
        sta VID_ADDR_M
        lda #STEP1
        adc #0
        sta VID_ADDR_H
        lda fcol
        jsr jump_fvec
@skip:  cpy fbot
        iny
        bcc @row
@r:     rts
@wide:  lda FV2_L,x             ; 257..320 wide
        sta fvec
        lda FV2_H,x
        sta fvec+1
        jmp @go
.endif
jump_fvec:
        jmp (fvec)

; One edge, from point tmp (the top) to point ptr (the bottom), into the left table
; (eside 0) or the right (1): x for every row. Bresenham's way: x moves q pixels a
; row, and one more whenever the remainders add up to a whole row (the error, in X).
; Eight loops, so that each does only what its edge needs: steep edges (moving less
; than a pixel a row, the most common) have no q to add.
edge:   ldx tmp
        ldy ptr
        lda PSY,x
        cmp ftop
        bcs @t
        sta ftop
@t:     lda PSY,y
        cmp fbot
        bcc @b
        sta fbot
@b:     sta eend
        inc eend                ; (one past the bottom row)
        sec
        sbc PSY,x
        sta edy                 ; rows (1..175)
        lda PSY,x
        sta erow
        lda PSXL,x
        sta ex
        lda PSXH,x
        sta ex+1
        lda eside
        asl
        asl
        sta ekind               ; side x 4 (+2 not steep, +1 going left)
        sec
        lda PSXL,y
        sbc ex
        sta dvd
        lda PSXH,y
        sbc ex+1
        sta dvd+1
        bpl @p
        inc ekind
        lda #0
        sec
        sbc dvd
        sta dvd
        lda #0
        sbc dvd+1
        sta dvd+1
@p:     lda dvd+1               ; |dx| < dy (steep): no division
        bne @div
        lda dvd
        cmp edy
        bcs @div
        sta er
        jmp @go
@div:   lda edy
        sta dvs
        jsr div16_8             ; |dx| / dy -> dvd, remainder A
        sta er
        lda dvd
        sta eq
        lda dvd+1
        sta eq+1
        inc ekind
        inc ekind
@go:    ldx ekind
        lda ek_l,x
        sta evec
        lda ek_h,x
        sta evec+1
        lda edy
        lsr
        tax                     ; the error starts half way
        ldy erow
        jmp (evec)
ek_l:   .byte <el_sr, <el_sl, <el_gr, <el_gl, <er_sr, <er_sl, <er_gr, <er_gl
ek_h:   .byte >el_sr, >el_sl, >el_gr, >el_gl, >er_sr, >er_sl, >er_gr, >er_gl

; general: x += q (or -= q) a row; steep: q = 0. Then the error: X -= r; when it
; goes below 0, X += dy and x moves one more.
.macro EDGE_LOOP tl, th, general, left
.local lp, nx
lp:     lda ex
  .ifdef USE_BLIT
        sta (tl),y
  .else
        sta tl,y
  .endif
        lda ex+1
  .ifdef USE_BLIT
        sta (th),y
  .else
        sta th,y
  .endif
  .if general
    .if left
        sec
        lda ex
        sbc eq
        sta ex
        lda ex+1
        sbc eq+1
        sta ex+1
    .else
        clc
        lda ex
        adc eq
        sta ex
        lda ex+1
        adc eq+1
        sta ex+1
    .endif
  .endif
        txa
        sec
        sbc er
        bcs nx
        adc edy
        tax
  .if left
        lda ex
        bne :+
        dec ex+1
:       dec ex
  .else
        inc ex
        bne :+
        inc ex+1
:
  .endif
        txa
nx:     tax
        iny
        cpy eend
        bne lp
        rts
.endmacro
.ifdef USE_BLIT
el_sr:  EDGE_LOOP xllp, xlhp, 0, 0
el_sl:  EDGE_LOOP xllp, xlhp, 0, 1
el_gr:  EDGE_LOOP xllp, xlhp, 1, 0
el_gl:  EDGE_LOOP xllp, xlhp, 1, 1
er_sr:  EDGE_LOOP xrlp, xrhp, 0, 0
er_sl:  EDGE_LOOP xrlp, xrhp, 0, 1
er_gr:  EDGE_LOOP xrlp, xrhp, 1, 0
er_gl:  EDGE_LOOP xrlp, xrhp, 1, 1
.else
el_sr:  EDGE_LOOP XLL, XLH, 0, 0
el_sl:  EDGE_LOOP XLL, XLH, 0, 1
el_gr:  EDGE_LOOP XLL, XLH, 1, 0
el_gl:  EDGE_LOOP XLL, XLH, 1, 1
er_sr:  EDGE_LOOP XRL, XRH, 0, 0
er_sl:  EDGE_LOOP XRL, XRH, 0, 1
er_gr:  EDGE_LOOP XRL, XRH, 1, 0
er_gl:  EDGE_LOOP XRL, XRH, 1, 1
.endif

; dvd (16) / dvs (8) -> dvd, remainder in A
.ifdef USE_MATH
; dvd (16) / dvs (8) -> dvd, remainder in A: on the math unit
div16_8:
        lda dvd
        sta MATH_A_LO
        lda dvd+1
        sta MATH_A_HI
        lda #0
        sta MATH_AH_LO
        sta MATH_AH_HI
        lda #MATH_DIV
        sta MATH_MODE
        lda dvs
        sta MATH_B_LO
        lda #0
        sta MATH_B_HI           ; go
        lda MATH_R0
        sta dvd
        lda MATH_R1
        sta dvd+1
        lda MATH_R2             ; the remainder: read it BEFORE writing MODE (that clears RESULT)
        pha
        lda #0                  ; (multiplies again, A's high byte 0)
        sta MATH_MODE
        sta MATH_A_HI
        pla
        rts
.else
div16_8:
        lda #0
        ldx #16
@l:     asl dvd
        rol dvd+1
        rol
        bcs @s
        cmp dvs
        bcc @n
@s:     sbc dvs
        inc dvd
@n:     dex
        bne @l
        rts
.endif

; ---- 320 STAs in a row: jump in at fill_end - 3 x width ------------------------------
fill_top:
.repeat 320
        sta VID_DATA
.endrep
fill_end:
        rts
FV_L:                           ; where to jump in for a run of 1..256 pixels
.repeat 256, i
        .byte <(fill_end - 3 * (i + 1))
.endrep
FV_H:
.repeat 256, i
        .byte >(fill_end - 3 * (i + 1))
.endrep
FV2_L:                          ; ... and 257..320
.repeat 64, i
        .byte <(fill_end - 3 * (i + 257))
.endrep
FV2_H:
.repeat 64, i
        .byte >(fill_end - 3 * (i + 257))
.endrep

; ---- Both pictures black (112,640 bytes: they lie one after the other) -------------
clear_buffers:
        lda #<BUF0
        sta VID_ADDR_L
        lda #>BUF0
        sta VID_ADDR_M
        lda #STEP1 | ^BUF0
        sta VID_ADDR_H
        lda #<352               ; 352 x 320
        sta tmp3
        lda #>352
        sta tmp4
@l:     lda #0
        jsr fill_top
        lda tmp3
        bne @d
        dec tmp4
@d:     dec tmp3
        lda tmp3
        ora tmp4
        bne @l
        rts

; ============================================================================
; Results: frames per second, could do, and the shares of a 60th
; ============================================================================
; From st_F (pictures), st_W (60ths), st_E/M/D (scan lines; 525 = a 60th):
;   fps = F x 60 / W      could = F x 31500 / (E + M + D)      E% = E x 4 / (F x 21)
results:
        lda st_F
        ora st_F+1
        bne @go
        ldx #9
        lda #0
@z:     sta r_fps,x
        dex
        bpl @z
        rts
@go:    ; fps (rounded)
        jsr na_F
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
        ; could do
        jsr na_F
        lda #<31500
        ldx #>31500
        jsr mul_n
        clc
        lda st_E
        adc st_M
        sta nb
        lda st_E+1
        adc st_M+1
        sta nb+1
        lda st_E+2
        adc st_M+2
        sta nb+2
        clc
        lda nb
        adc st_D
        sta nb
        lda nb+1
        adc st_D+1
        sta nb+1
        lda nb+2
        adc st_D+2
        sta nb+2
        lda nb
        ora nb+1
        ora nb+2
        beq @nd
        jsr div24
        lda na
        sta r_could
        lda na+1
        sta r_could+1
@nd:    ; the shares
        ldx #0
        jsr share
        sta r_pe
        stx r_pe+1
        ldx #3
        jsr share
        sta r_pm
        stx r_pm+1
        ldx #6
        jsr share
        sta r_pd
        stx r_pd+1
        rts

; (st_E + X) x 4 / (F x 21), rounded -> A low, X high
share:  lda st_E,x
        sta na
        lda st_E+1,x
        sta na+1
        lda st_E+2,x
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

; na x (A low, X high) -> na (24 bits)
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

; na = (na + nb/2) / nb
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
; na / nb -> na, remainder nrem (24 bits)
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

; ---- At the end of a test: its averages over the serial port -----------------------
report: lda tF
        ora tF+1
        bne @go
        rts
@go:    lda tF
        sta st_F
        lda tF+1
        sta st_F+1
        lda tW
        sta st_W
        lda tW+1
        sta st_W+1
        ldx #2
@c:     lda tE,x
        sta st_E,x
        lda tM,x
        sta st_M,x
        lda tD,x
        sta st_D,x
        dex
        bpl @c
        jsr results
        ldx scene
        lda SC_NAME_L,x
        ldy SC_NAME_H,x
        sta ptr
        sty ptr+1
        ldy #0
@n:     lda (ptr),y
        beq @pad
        jsr ser_putc
        iny
        bne @n
@pad:   cpy #26
        bcs @f
        lda #' '
        jsr ser_putc
        iny
        bne @pad
@f:     lda #<t_sfps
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
        lda #<t_serase
        ldx #>t_serase
        jsr ser_puts
        lda r_pe
        ldx r_pe+1
        ldy #3
        jsr ser_num
        lda #<t_smath
        ldx #>t_smath
        jsr ser_puts
        lda r_pm
        ldx r_pm+1
        ldy #3
        jsr ser_num
        lda #<t_sdraw
        ldx #>t_sdraw
        jsr ser_puts
        lda r_pd
        ldx r_pd+1
        ldy #3
        jsr ser_num
        lda #'%'
        jsr ser_putc
        lda #13
        jsr ser_putc
        lda #10
        jmp ser_putc

; ---- The serial port, directly (the kernel's CHROUT would print on our screen too) --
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
; A low, X high, right-aligned in Y characters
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

; A low, X high -> decbuf: nw characters, right-aligned, spaces in front
to_dec: sta na
        stx na+1
        ldx nw
        dex
@d:     lda #0                  ; divide by 10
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
decbuf  = $8410                 ; (8)

; ============================================================================
; The dashboard (text rows 22..29: opaque, blue, in front of the picture)
; ============================================================================
text_setup:
        lda #VM_40COL
        sta VID_MODE
        lda #0
        sta VID_SCROLL
        sta VID_CURSOR
        ; every row: spaces; rows 0..21 transparent, 22..31 blue
        lda #0
        sta VID_ADDR_L
        sta VID_ADDR_M
        lda #STEP1
        sta VID_ADDR_H
        ldx #0
@row:   ldy #128
        lda #$01                ; (white on transparent)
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
        lda #DASH+4
        ldx #1
        ldy #<t_fps
        sty ptr
        ldy #>t_fps
        sty ptr+1
        jsr print_at
        lda #DASH+5
        ldx #1
        ldy #<t_shares
        sty ptr
        ldy #>t_shares
        sty ptr+1
        jsr print_at
        lda #DASH+7
        ldx #1
        ldy #<t_keys
        sty ptr
        ldy #>t_keys
        sty ptr+1
        jmp print_at

; The test's name, its counts, its number
dash_scene:
        lda #C_VAL
        sta pcolor
        lda #DASH+2             ; clear the name's row
        ldx #1
        ldy #<t_blank
        sty ptr
        ldy #>t_blank
        sty ptr+1
        jsr print_at
        ldx scene
        lda SC_NAME_L,x
        sta ptr
        lda SC_NAME_H,x
        sta ptr+1
        lda #DASH+2
        ldx #1
        jsr print_at
        ; "TEST n/9"
        lda #C_TITLE
        sta pcolor
        lda #DASH
        ldx #36
        jsr text_pos
        lda scene
        clc
        adc #'1'
        jsr put_ch
        lda #'/'
        jsr put_ch
        lda #'0' + NSCENES
        jsr put_ch
        ; counts: points, lines (edges), faces
        lda #C_DASH
        sta pcolor
        lda #DASH+3
        ldx #1
        ldy #<t_counts
        sty ptr
        ldy #>t_counts
        sty ptr+1
        jsr print_at
        lda #C_VAL
        sta pcolor
        ldx scene
        lda SC_INFO_L,x
        sta ptr2
        lda SC_INFO_H,x
        sta ptr2+1
        lda #DASH+3
        ldx #1
        jsr text_pos
        ldy #0
        jsr info_num
        lda #DASH+3
        ldx #12
        jsr text_pos
        ldy #2
        jsr info_num
        lda #DASH+3
        ldx #24
        jsr text_pos
        ldy #4
        jsr info_num
        jsr show_hold
        ; the numbers: blank until the first second is over
        lda #0
        ldx #9
@z:     sta r_fps,x
        dex
        bpl @z
        jmp show_results

info_num:
        lda (ptr2),y
        pha
        iny
        lda (ptr2),y
        tax
        pla
        ldy #4
        jmp put_num

show_hold:
        lda #C_TITLE
        sta pcolor
        lda #DASH+2
        ldx #35
        ldy #<t_auto
        sty ptr
        ldy #>t_auto
        sty ptr+1
        lda hold
        beq @a
        ldy #<t_hold
        sty ptr
        ldy #>t_hold
        sty ptr+1
@a:     lda #DASH+2
        ldx #35
        jmp print_at

show_results:
        lda #C_VAL
        sta pcolor
        lda #DASH+4
        ldx #19
        jsr text_pos
        lda r_fps
        ldx r_fps+1
        ldy #3
        jsr put_num
        lda #DASH+4
        ldx #34
        jsr text_pos
        lda r_could
        ldx r_could+1
        ldy #5
        jsr put_num
        lda #DASH+5
        ldx #7
        jsr text_pos
        lda r_pe
        ldx r_pe+1
        ldy #3
        jsr put_num
        lda #DASH+5
        ldx #19
        jsr text_pos
        lda r_pm
        ldx r_pm+1
        ldy #3
        jsr put_num
        lda #DASH+5
        ldx #31
        jsr text_pos
        lda r_pd
        ldx r_pd+1
        ldy #3
        jmp put_num

; A low, X high, right-aligned in Y characters, at the port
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

; The string at (ptr) at row A, column X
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

; Port 0 to text row A, column X
text_pos:
        sta VID_ADDR_M          ; (row x 256)
        txa
        asl
        sta VID_ADDR_L
        lda #STEP1
        sta VID_ADDR_H
        rts

; ============================================================================
; Setting up, and leaving
; ============================================================================
copy_tables:                    ; the quarter squares, to page-aligned RAM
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

pal_point:                      ; port 0 to palette byte A x 2 (+ 256 if C)
        sta VID_ADDR_L
        lda #>(VRAM_PALETTE & $FFFF)
        adc #0
        sta VID_ADDR_M
        lda #STEP1 | ^VRAM_PALETTE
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

set_palette:                    ; the ramps: entries PAL_FIRST..
        lda #PAL_FIRST * 2
        clc
        jsr pal_point
        ldx #0
@p:     lda PALDATA,x
        sta VID_DATA
        inx
        cpx #<PALBYTES
        bne @p
        rts

leave:  lda #0
        sta VID_L0+LR_CONFIG
        sta VID_BACKDROP
        sta VID_MODE            ; 80 columns again
        sta VID_SCROLL
        jsr restore_palette
        lda #SCR_COLOR_DEFAULT
        sta SCR_COLOR
        lda #1                  ; every cell's colors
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
        lda #FF                 ; clear the screen
        jsr K_CHROUT
        jmp BASIC_COLD          ; (we used BASIC's memory: start it fresh)

; ============================================================================
; Text
; ============================================================================
.ifdef USE_BLIT
t_banner: .byte 13, 10, "SPIN3DB: THE BLITTER ($D800) DRAWS, THE MATH UNIT MULTIPLIES.", 13, 10
          .byte "EACH TEST'S AVERAGE: PICTURES A SECOND (FPS),", 13, 10
          .byte "HOW MANY IT COULD DRAW, AND THE SHARE OF A 60TH OF A SECOND SPENT", 13, 10
          .byte "WIPING, ON 3D MATH, AND DRAWING.", 13, 10, 0
.elseif .defined(USE_MATH)
t_banner: .byte 13, 10, "SPIN3DM: WITH THE MATH UNIT ($D300) FOR MULTIPLY AND DIVIDE.", 13, 10
          .byte "EACH TEST'S AVERAGE: PICTURES A SECOND (FPS),", 13, 10
          .byte "HOW MANY IT COULD DRAW, AND THE SHARE OF A 60TH OF A SECOND SPENT", 13, 10
          .byte "WIPING, ON 3D MATH, AND DRAWING.", 13, 10, 0
.else
t_banner: .byte 13, 10, "SPIN3D: 3D BENCHMARK. EACH TEST'S AVERAGE: PICTURES A SECOND (FPS),", 13, 10
          .byte "HOW MANY IT COULD DRAW, AND THE SHARE OF A 60TH OF A SECOND SPENT", 13, 10
          .byte "WIPING, ON 3D MATH, AND DRAWING.", 13, 10, 0
.endif
t_sfps:   .byte "FPS", 0
t_scould: .byte "  COULD DO", 0
t_serase: .byte "  ERASE", 0
t_smath:  .byte "%  MATH", 0
t_sdraw:  .byte "%  DRAW", 0
t_bye:    .byte "SPIN3D DONE", 13, 10, 0
.ifdef USE_BLIT
t_title:  .byte "3D BENCHMARK + BLITTER        TEST", 0
.elseif .defined(USE_MATH)
t_title:  .byte "3D BENCHMARK + MATH UNIT      TEST", 0
.else
t_title:  .byte "MIRAGE 64 3D BENCHMARK        TEST", 0
.endif
t_fps:    .byte "FRAMES PER SECOND       COULD DO", 0
t_shares: .byte "ERASE    %   MATH    %   DRAW    %", 0
t_keys:   .byte "SPACE NEXT B BACK H HOLD P STOP Q QUIT", 0
t_counts: .byte "     POINTS      LINES      FACES", 0
t_blank:  .byte "                                  ", 0
t_auto:   .byte "AUTO", 0
t_hold:   .byte "HOLD", 0

.include "spin3d_data.inc"

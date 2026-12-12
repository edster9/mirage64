; ============================================================================
; Mirage 64 — STARLANE, the flagship space game (sw/games/starlane.s)
; ============================================================================
;     RUN "GAMES/STARLANE"
;
; Milestone 1: flight and combat. Pirates attack near a station; shoot them,
; wave after wave. Milestone 2 (starlane/station.s): docking, the station, the
; market, cargo. Milestone 3 (starlane/galaxy.s): 64 star systems, the chart,
; fuel and hyperspace, planets, prices and pirates by system. (The story later.)
;
; Controls (pad 1, analog sticks; or the keyboard):
;   left stick / arrows      pitch (push forward: nose down) and roll
;   right stick up-down / W S   throttle (assisted) or thrust (Newtonian)
;   right stick sideways / A D  yaw (a slow turn)
;   R1 or CROSS / SPACE      fire
;   TRIANGLE / N             flight assist on and off (Newtonian flight)
;   CIRCLE / C               the docking computer (once bought)
;   L1 / H                   the hyperspace jump (a course set on the station's chart)
;   SQUARE / BACKSPACE       sell (at the station's market)
;   START / ENTER            start          SELECT / ESC / Q: quit
;
; How it works:
;   - YOU are always at the middle, looking along +z (x right, y up). When you
;     turn, the whole universe turns the other way around you; when you move, it
;     moves past you. Every object keeps its place (24 bits a coordinate) and its
;     own three direction arrows, SIDE, ROOF and NOSE (16 bits, 16384 = 1.0), all
;     seen from the cockpit. A turn is two small steps per pair of coordinates:
;         p += q x angle ;  q -= p x angle
;     (stable for ever, no sines or cosines: the way Elite did it on a 6502).
;     The math unit ($D300) does the multiplying.
;   - Flight assist (the default) steers your velocity back towards the nose, like
;     a plane in space; without it (Newtonian), the velocity is a vector that only
;     the engines change: turn round and you keep drifting the old way.
;   - Drawing: two 320 x 176 pictures, 256 colors (shown in turn). The blitter
;     wipes the hidden one; the 6502 plots stars and dust; each ship is turned and
;     projected on the math unit, its faces lit by a light that turns with the
;     universe, and each face becomes one SPANS job for the blitter. Faces are
;     CLIPPED: an edge is walked only over the rows inside the picture, and each
;     row's ends are held inside it, so ships can slide off the edges.
;   - The cockpit is the text layer (our own characters: gauge bars, the
;     scanner's ellipse); the scanner's contacts and the crosshair are sprites.
;
; The ships, colors, characters and sprites come from sw/tools/make_starlane_data.py.
; It takes over the machine (loads at $1000) and leaves through BASIC's cold start.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Video memory ------------------------------------------------------------
BUF0    = $02000                ; the two pictures (320 x 176, 1 byte a pixel)
BUF1    = $0FC00
VIEW_H  = 176
DASH    = 22                    ; the cockpit's first text row
STEP1   = VID_INCR_1
; ---- The world ---------------------------------------------------------------
MAXOBJ  = 16                    ; ships and the station
NPART   = 64                    ; dust and debris
NSTAR   = 32                    ; far stars (directions only)
NDUST   = 20
NEAR    = 24                    ; nothing nearer than this is drawn
MAXV    = $2000                 ; top speed: 32 units a frame (8.8)
MAXREV  = $0800                 ; top speed backwards: 8
ACCEL   = $20                   ; assisted: the speed changes by 1/8 unit a frame, a frame
T_NONE    = 0
T_STATION = 1
T_PIRATE  = 2
T_DEMO    = 3                   ; the title's ship
S_TITLE = 0
S_PLAY  = 1
S_DEAD  = 2
; text colors: background x 16 + foreground (entry 9: the panel, opaque; 0: see-through)
C_PANEL = $9E                   ; light blue on the panel
C_LABEL = $9F                   ; light grey
C_GOOD  = $95                   ; green
C_WARN  = $97                   ; yellow
C_BAD   = $92                   ; red
C_LINE  = $9A                   ; dim
C_MSG   = $07                   ; yellow on see-through (messages over the view)
C_TITLE = $07
C_SUB   = $0E

; ---- Zero page (BASIC's: free while we run) -------------------------------------
tmp     = $02
tmp2    = $03
tmp3    = $04
tmp4    = $05
ptr     = $06                   ; (2)
ptr2    = $08                   ; (2)
xllp    = $0A                   ; (2 each) the edge tables in use: left low/high, right low/high
xlhp    = $0C
xrlp    = $0E
xrhp    = $10
tlp     = $12                   ; (2 each) this edge's tables
thp     = $14
tset    = $16                   ; 0 or 1: which set of edge tables
back    = $17                   ; the picture being drawn: 0 or 1
bufhi   = $18                   ; its video address, bits 15..8
dt      = $19                   ; 60ths of a second since the last picture (1..3)
last_fr = $1A
rng     = $1B                   ; (2)
state   = $1D
stimer  = $1E                   ; (2) frames left in this state (DEAD), or till the next wave
ang     = $20                   ; (2) the angle being applied (x 1/4096 radian x 16)
m24     = $22                   ; (3) mul24's number
d24     = $25                   ; (3) and its answer
roll_in = $28                   ; this frame's turn rates (signed, -64..64)
pitch_in = $29
yaw_in  = $2A
thr_in  = $2B
thr     = $2C                   ; (2) the throttle (assisted): the speed we want (8.8)
vel     = $2E                   ; (6) our velocity, seen from the cockpit (8.8 each: x, y, z)
frac    = $34                   ; (3) the fractions of a unit moved, so far
disp    = $37                   ; (3) this frame's move, whole units (signed)
newton  = $3A                   ; 1: flight assist off
shield  = $3B
energy  = $3C
ltemp   = $3D                   ; the laser's heat
lcool   = $3E                   ; frames till the next shot
lbeam   = $3F                   ; frames the beam still shows
kills   = $40                   ; (2) BCD
wave    = $42
nlive   = $43                   ; pirates alive
btn     = $44                   ; bits: 0 fire, 1 assist, 2 start, 3 quit (held)
btn_new = $45                   ; (pressed this frame)
btn_old = $46
lightv  = $47                   ; (6) the light, seen from the cockpit (2.14)
obj     = $4D                   ; the object being worked on
tidy_i  = $4E                   ; whose arrows are straightened this frame
frames  = $4F
msg_t   = $50                   ; frames the message stays
overheat = $51
hitflash = $52                  ; frames the cockpit flashes red (we were hit)
quit    = $53
pcolor  = $54
nv      = $55                   ; the shape being drawn: corners, faces
nf      = $56
vi      = $57
fpos    = $58                   ; where this face's corners are in its list
fcnt    = $59
shp     = $5A
vx_p    = $5B                   ; (2 each) the shape's lists
vy_p    = $5D
vz_p    = $5F
fn_p    = $61
fh_p    = $63
fi_p    = $65
fidx    = $67
eye     = $68                   ; (6) the eye, in the object's own frame (world units)
lm      = $6E                   ; (3) the light, in the object's frame (127 = 1.0)
fy0     = $71                   ; (2) the face's top and bottom (signed)
fy1     = $73
fx0     = $75                   ; (2) and its left and right
fx1     = $77
rtop    = $79                   ; the rows it covers inside the picture
rbot    = $7A
fcol    = $7B
etop    = $7C                   ; an edge: its top corner and bottom corner
ebot    = $7D
eside   = $7E                   ; 0 left, 1 right
esign   = $7F                   ; 1: x goes left on the way down
xt      = $80                   ; (2 each)
yt      = $82
xb      = $84
yb      = $86
edy     = $88                   ; (2)
adx     = $8A                   ; (2)
ek      = $8C                   ; (2)
xfp     = $8E                   ; (4) x on this row: fraction (2), whole (2)
step    = $92                   ; (4)
r0      = $96
r1      = $97
neglo   = $98                   ; what a row's end becomes when it is off the left ...
neghi   = $99
ovlo    = $9A                   ; ... or the right of the picture
ovhi    = $9B
lx0     = $A0                   ; (2) a line from (lx0, ly0) to (lx1, ly1), color lcol
ly0     = $A2
lx1     = $A3                   ; (2)
ly1     = $A5
ddx     = $A6                   ; (2)
ady     = $A8
up      = $A9
lcol    = $AA
u16     = $AB                   ; (2 each) scratch numbers
v16     = $AD
w16     = $AF
t32     = $B1                   ; (4)
pk      = $B5                   ; a particle's coordinates (2 each)
pkx     = $B5
pky     = $B7
pkz     = $B9
ai_s    = $BB                   ; (2 each) where you are, seen from a pirate
ai_r    = $BD
ai_n    = $BF
; the object being worked on: its place and arrows (30 bytes, copied in and out)
; A coordinate: a fraction (1/256 of a unit: what the turning steps leave over, so a
; turn can't creep things nearer or farther), then 24 bits of whole units.
W       = $C1
wxf     = $C1                   ; x: the fraction ...
wx      = $C2                   ; ... (3: low, high, top) the whole units
wyf     = $C5
wy      = $C6
wzf     = $C9
wz      = $CA
wsx     = $CD                   ; (2 each) SIDE
wsy     = $CF
wsz     = $D1
wrx     = $D3                   ; ROOF
wry     = $D5
wrz     = $D7
wnx     = $D9                   ; NOSE
wny     = $DB
wnz     = $DD
WSIZE   = 30
d24f    = $DF                   ; mul24's answer: the fraction
fire_on = $8750                 ; (a pirate's shot this frame: its index + 1)
gm_tmp  = $8751
pnum    = $9C                   ; the pad we listen to: 0 or 1
pboff   = $9D                   ; (x 2: its buttons)
psoff   = $9E                   ; (x 4: its sticks)

; ---- RAM ($7800-$9AFF: above the program, below the DOS) ------------------------
XLL     = $9000                 ; a face's left and right ends, row by row (set 0) ...
XLL2    = $9400                 ; ... and set 1 (the blitter reads one while the next is made)
                                ; (moved up from $7000 in milestone 3: the program grew)
VXL     = $7800                 ; the shape's corners, turned and moved (view space) ...
VXH     = $7820
VYL     = $7840
VYH     = $7860
VZL     = $7880
VZH     = $78A0
SXL     = $78C0                 ; ... and on the screen (signed, held within +-16000)
SXH     = $78E0
SYL     = $7900
SYH     = $7920
PV      = $7940                 ; (9) a face's corners, as a closed ring
OBJW    = $7A00                 ; the objects' places and arrows: 30 lists of MAXOBJ
O_TYPE  = $7BE0
O_SHAPE = $7BF0
O_SPD   = $7C00
O_HP    = $7C10
O_AI    = $7C20                 ; a pirate: 0 attack, else frames left breaking away
O_TMR   = $7C30
O_FIRE  = $7C40                 ; frames till its next shot
O_ROLL  = $7C50                 ; its own turn rates
O_PITCH = $7C60
O_ORD   = $7C70                 ; the drawing order
O_KEYL  = $7C80                 ; its depth (to draw far ones first)
O_KEYH  = $7C90
O_CON   = $7CA0                 ; 1: its middle is on the screen (for its laser)
O_CXL   = $7CB0
O_CXH   = $7CC0
O_CY    = $7CD0
P_XL    = $7D00                 ; particles: dust (kind 1), debris (2)
P_XH    = $7D40
P_YL    = $7D80
P_YH    = $7DC0
P_ZL    = $7E00
P_ZH    = $7E40
P_K     = $7E80
P_L     = $7EC0                 ; debris: frames to live
P_VX    = $7F00                 ; debris: its own velocity
P_VY    = $7F40
P_VZ    = $7F80
S_XL    = $8000                 ; far stars: directions (about 16000 long)
S_XH    = $8020
S_YL    = $8040
S_YH    = $8060
S_ZL    = $8080
S_ZH    = $80A0
font_save = $8100               ; (1 KB) the characters we replace
pal_save  = $8500               ; (512) the palette
old_spd   = $8700
old_cinv  = $8701               ; (2)
ndraw     = $8703
key_in    = $8704
mtext     = $8705               ; (2) the message shown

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
        lda VID_FRAME           ; a seed for the random numbers
        ora #1
        sta rng
        lda #$A5
        sta rng+1
        jsr save_state
        jsr video_setup
        jsr sound_setup
        jsr init_stars
        lda #0
        sta quit
        sta back
        sta tset
        jsr set_tabs
        jsr set_back
        lda VID_FRAME
        sta last_fr
        lda #$FF                ; (keys held now, as Enter after RUN, aren't presses)
        sta btn_old
        jsr title_start

frame:  jsr read_input
        lda state               ; docking, docked, launching: their own frame
        cmp #S_DOCKING
        bcc @world
        lda #0                  ; (out of the tube, the ship starts from still)
        sta rot_r
        sta rot_r+1
        sta rot_r+2
        jsr dock_frame
        jsr msg_tick
        jsr blt_wait
        jmp @end
@world: jsr flight
        jsr clear_view          ; the blitter wipes the hidden picture ...
        jsr turn_misc           ; ... while we move the world
        jsr update_objects
        jsr update_parts
        jsr update_stars
        jsr game_logic
        jsr blt_wait
        jsr draw_stars
        jsr draw_parts
        jsr draw_objects
        jsr draw_lasers
        jsr blt_wait
        jsr cockpit
@end:   jsr sound_frame
        jsr flip
        lda quit
        bne leave
        inc frames
        jmp frame

; ---- Leave: everything back as we found it -------------------------------------------
leave:  jsr blt_wait
        lda #0
        sta VID_L0+LR_CONFIG
        sta VID_BACKDROP
        sta VID_MODE            ; 80 columns again
        sta VID_SCROLL
        sta VID_SPRITES
        sta SID_MODE_VOL
        sta SID_CTRL
        sta SID_CTRL+7
        sta SID_CTRL+14
        jsr restore_state
        lda #SCR_COLOR_DEFAULT
        sta SCR_COLOR
        lda #1                  ; every cell's colors, and spaces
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
        lda #12                 ; (clear the screen)
        jsr K_CHROUT
        jmp BASIC_COLD          ; (we used BASIC's memory: start it fresh)

; ---- Show the picture just drawn (at the next blank), and count the time --------------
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
        lda VID_FRAME
        tax
        sec
        sbc last_fr
        stx last_fr
        beq @one
        cmp #4
        bcc @ok
        lda #3
@ok:    sta dt
        jmp set_back
@one:   lda #1
        sta dt
set_back:
        ldx back
        lda bufhi_t,x
        sta bufhi
        rts
tbase:  .byte <(BUF0 >> 9), <(BUF1 >> 9)
bufhi_t: .byte >(BUF0 & $FFFF), >(BUF1 & $FFFF)

; ---- The blitter wipes the hidden picture (black) ----------------------------------
clear_view:
        jsr blt_wait
        lda #0
        sta BLT_DST
        sta BLT_VALUE
        sta BLT_DSTEP+1
        sta BLT_HEIGHT+1
        lda bufhi
        sta BLT_DST+1
        lda #0
        sta BLT_DST+2
        lda #1
        sta BLT_DSTEP
        lda #<320
        sta BLT_WIDTH
        sta BLT_DROW
        lda #>320
        sta BLT_WIDTH+1
        sta BLT_DROW+1
        lda #VIEW_H
        sta BLT_HEIGHT
        lda #BM_FILL | BM_RECT
        sta BLT_MODE
        sta BLT_GO
        rts

blt_wait:
@w:     bit BLT_STATUS
        bmi @w
        rts

; ============================================================================
; Input: the sticks, the pad's buttons, the keyboard
; ============================================================================
; A stick (0..255, 128 the middle) -> a signed rate through the curve table
.macro STICK_RATE reg
        ldy psoff               ; (pad 1's sticks, or pad 2's: 4 bytes on)
        lda reg,y
        sec
        sbc #128
        bcs :+                  ; (128..255: right / down)
        eor #$FF                ; (0..127: |d| = 127 - v ... close enough: 128 - v - 1)
        tax
        lda STICK,x
        eor #$FF
        clc
        adc #1
        jmp :++
:       tax
        lda STICK,x
:
.endmacro

read_input:
        lda #0
        sta roll_in
        sta pitch_in
        sta yaw_in
        sta thr_in
        sta tmp                 ; buttons
        sta tmp4                ; (more buttons: btn2)
        lda PAD_STATUS          ; which pad: pad 1 if it answers, else pad 2
        lsr
        bcs @p1
        lsr
        bcs @p2
        jmp @keys
@p1:    lda #0
        beq :+
@p2:    lda #1
:       sta pnum
        asl
        sta pboff               ; (its buttons: 2 bytes on)
        asl
        sta psoff
        ldy pnum
        lda PAD_ID1,y
        cmp #$73
        beq :+
        jmp @dpad
:       STICK_RATE PAD1_LX      ; right: roll right
        sta roll_in
        STICK_RATE PAD1_LY      ; pulled back (down): nose up
        sta pitch_in
        STICK_RATE PAD1_RX
        cmp #$80                ; (yaw: half as fast, the sign kept)
        ror
        sta yaw_in
        STICK_RATE PAD1_RY      ; pushed up: faster
        eor #$FF
        clc
        adc #1
        sta thr_in
@dpad:  ldy pboff
        lda PAD1,y              ; the d-pad: pitch and roll (a digital pad, or the analog one's)
        and #$10                ; UP: nose down
        beq :+
        lda #<-40
        sta pitch_in
:       ldy pboff
        lda PAD1,y
        and #$40                ; DOWN: nose up
        beq :+
        lda #40
        sta pitch_in
:       ldy pboff
        lda PAD1,y
        and #$80                ; LEFT
        beq :+
        lda #<-40
        sta roll_in
:       ldy pboff
        lda PAD1,y
        and #$20                ; RIGHT
        beq :+
        lda #40
        sta roll_in
:       ldy pboff
        lda PAD1H,y
        and #$02                ; R2: faster
        beq :+
        lda #40
        sta thr_in
:       ldy pboff
        lda PAD1H,y
        and #$01                ; L2: slower
        beq :+
        lda #<-40
        sta thr_in
:       ldy pboff
        lda PAD1H,y
        and #$48                ; R1 or CROSS: fire
        beq :+
        lda #1
        ora tmp
        sta tmp
:       ldy pboff
        lda PAD1H,y
        and #$10                ; TRIANGLE: flight assist
        beq :+
        lda #2
        ora tmp
        sta tmp
:       ldy pboff
        lda PAD1,y
        and #$08                ; START
        beq :+
        lda #4
        ora tmp
        sta tmp
:       ldy pboff
        lda PAD1H,y
        and #$80                ; SQUARE: sell
        beq :+
        lda #1
        ora tmp4
        sta tmp4
:       lda PAD1H,y
        and #$20                ; CIRCLE: the docking computer
        beq :+
        lda #2
        ora tmp4
        sta tmp4
:       lda PAD1H,y
        and #$04                ; L1: the hyperspace jump
        beq :+
        lda #4
        ora tmp4
        sta tmp4
:       lda PAD1,y
        and #$01                ; SELECT: quit
        beq @keys
        lda #8
        ora tmp
        sta tmp
@keys:  ldx #KEYN - 1           ; the keyboard
@k:     ldy key_byte,x
        lda KBD_KEYS,y
        and key_bit,x
        beq @kn
        lda key_var,x
        beq @kb
        cmp #1
        beq @k2
        tay                     ; a rate: (variable, value)
        lda key_val,x
        sta 0,y
        jmp @kn
@kb:    lda key_val,x           ; a button
        ora tmp
        sta tmp
        jmp @kn
@k2:    lda key_val,x           ; a button of btn2
        ora tmp4
        sta tmp4
@kn:    dex
        bpl @k
@drain: lda KBD_STATUS          ; (the key events themselves: not needed)
        bpl @b
        sta KBD_EVENT
        jmp @drain
@b:     lda pitch_in            ; the directions (menus): from the stick, d-pad or arrows
        cmp #$80
        bcc :+
        cmp #<-20
        bcs @dl
        lda #$10                ; up
        bne @dor
:       cmp #21
        bcc @dl
        lda #$20                ; down
@dor:   ora tmp
        sta tmp
@dl:    lda roll_in
        cmp #$80
        bcc :+
        cmp #<-20
        bcs @dd
        lda #$40                ; left
        bne @dor2
:       cmp #21
        bcc @dd
        lda #$80                ; right
@dor2:  ora tmp
        sta tmp
@dd:    lda tmp
        sta btn
        eor btn_old
        and btn
        sta btn_new
        lda btn
        sta btn_old
        lda tmp4
        sta btn2
        eor btn2_old
        and btn2
        sta btn2_new
        lda btn2
        sta btn2_old
        rts
; USB key numbers: byte = n / 8, bit = n % 8. Arrows (up: nose down), W S, A D, Space,
; N, Enter, Esc, Q
; (and Backspace: sell, C: the docking computer, H: the hyperspace jump)
KEYN = 16
key_byte: .byte 82/8, 81/8, 80/8, 79/8, 26/8, 22/8, 4/8, 7/8, 44/8, 17/8, 40/8, 41/8, 20/8, 42/8, 6/8, 11/8
key_bit:  .byte 1<<(82&7), 1<<(81&7), 1<<(80&7), 1<<(79&7), 1<<(26&7), 1<<(22&7), 1<<(4&7), 1<<(7&7)
          .byte 1<<(44&7), 1<<(17&7), 1<<(40&7), 1<<(41&7), 1<<(20&7), 1<<(42&7), 1<<(6&7), 1<<(11&7)
key_var:  .byte pitch_in, pitch_in, roll_in, roll_in, thr_in, thr_in, yaw_in, yaw_in, 0, 0, 0, 0, 0, 1, 1, 1
key_val:  .byte <-40, 40, <-40, 40, 40, <-40, <-24, 24, 1, 2, 4, 8, 8, 1, 2, 4

; ============================================================================
; Flight: your turn rates and your velocity -> this frame's angles and move
; ============================================================================
flight: lda state
        cmp #S_PLAY
        beq @play
        lda #0                  ; title / dead: no flying (the title turns slowly)
        sta pitch_in
        sta yaw_in
        sta thr_in
        sta vel
        sta vel+1
        sta vel+2
        sta vel+3
        sta vel+4
        sta vel+5
        sta roll_in
        sta rot_r
        sta rot_r+1
        sta rot_r+2
        lda state
        beq :+
        jmp @mv
:
        lda #3                  ; (the title: the stars drift round)
        sta yaw_in
        lda #1
        sta pitch_in
        jmp @mv
@play:  jsr ease_turn            ; the turn rates follow the stick, eased
        jsr autopilot            ; (the docking computer may take the controls:
        ldx #2                   ;  its rates are ours then, so letting go is smooth)
:       lda roll_in,x
        sta rot_r,x
        dex
        bpl :-
        lda btn_new             ; flight assist on / off
        and #2
        beq @thr
        lda newton
        eor #1
        sta newton
        bne @off
        lda vel+5               ; assist back on: the throttle takes the speed we have
        sta thr+1
        lda vel+4
        sta thr
        ldx #4
        jsr clamp_v
        lda #<t_assist_on
        ldx #>t_assist_on
        jsr message
        jmp @thr
@off:   lda #<t_assist_off
        ldx #>t_assist_off
        jsr message
@thr:   ; the throttle input x dt x 2: assisted, the throttle; Newtonian, a push along the nose
        lda thr_in
        jsr times_dt2           ; -> u16 (signed)
        lda newton
        beq :+
        jmp @push
:       clc
        lda thr
        adc u16
        sta thr
        lda thr+1
        adc u16+1
        sta thr+1
        bpl @fwd
        cmp #>(-MAXREV)         ; reverse: down to a quarter of top speed backwards
        bcs @tok
        lda #<(-MAXREV)
        sta thr
        lda #>(-MAXREV)
        sta thr+1
        jmp @tok
@fwd:   cmp #>MAXV
        bcc @tok
        lda #<MAXV
        sta thr
        lda #>MAXV
        sta thr+1
@tok:   ; assisted: the sideways drift fades (v += (0 - v) / 32), and the speed along
        ; the nose follows the throttle as fast as the engines can: ACCEL a frame
        ldx #0
        jsr ease0
        ldx #2
        jsr ease0
        sec
        lda thr
        sbc vel+4
        sta u16
        lda thr+1
        sbc vel+5
        sta u16+1
        lda #ACCEL              ; the most it may change: ACCEL x dt
        ldy dt
        dey
        beq :+
        asl
        dey
        beq :+
        adc #ACCEL
:       sta tmp
        lda u16+1
        bmi @slow
        bne @capu               ; faster, by more than the engines give: just that
        lda u16
        cmp tmp
        bcc @add
@capu:  lda tmp
        sta u16
        lda #0
        sta u16+1
        jmp @add
@slow:  cmp #$FF
        bne @capd
        lda #0
        sec
        sbc tmp
        cmp u16
        bcc @add
        beq @add
@capd:  lda #0
        sec
        sbc tmp
        sta u16
        lda #$FF
        sta u16+1
@add:   clc
        lda vel+4
        adc u16
        sta vel+4
        lda vel+5
        adc u16+1
        sta vel+5
        jmp @mv
@push:  clc
        lda vel+4
        adc u16
        sta vel+4
        lda vel+5
        adc u16+1
        sta vel+5
        ldx #4
        jsr clamp_v
@mv:    ; this frame's move: v x dt, whole units (fractions kept)
        ldx #0
@ax:    lda vel,x
        sta u16
        lda vel+1,x
        sta u16+1
        ldy dt
        lda #0
        sta v16
        sta v16+1
@m:     clc
        lda v16
        adc u16
        sta v16
        lda v16+1
        adc u16+1
        sta v16+1
        dey
        bne @m
        txa
        lsr
        tay                     ; (axis 0..2)
        clc
        lda frac,y
        adc v16
        sta frac,y
        lda v16+1
        adc #0
        sta disp,y
        inx
        inx
        cpx #6
        bne @ax
        rts

; v (axis X) += (0 - v) / 16
ease0:  sec
        lda #0
        sbc vel,x
        sta u16
        lda #0
        sbc vel+1,x
        jmp shr4_add
; v (axis X) += (A:u16) / 32  (A = high byte)
shr4_add:
        ldy #5
@s:     cmp #$80
        ror
        ror u16
        dey
        bne @s
        sta u16+1
        clc
        lda vel,x
        adc u16
        sta vel,x
        lda vel+1,x
        adc u16+1
        sta vel+1,x
        rts

; hold a velocity within +-MAXV
clamp_v:
        lda vel+1,x
        bmi @n
        cmp #>MAXV
        bcc @r
        lda #<MAXV
        sta vel,x
        lda #>MAXV
        sta vel+1,x
@r:     rts
@n:     cmp #<(-(>MAXV))
        bcs @r
        lda #0
        sta vel,x
        lda #<(-(>MAXV))
        sta vel+1,x
        rts

; u16 = A (signed) x dt x 2
times_dt2:
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx u16+1
        asl
        rol u16+1
        sta u16
        sta tmp
        lda u16+1
        sta tmp2
        ldy dt
@a:     dey
        beq @r
        clc
        lda u16
        adc tmp
        sta u16
        lda u16+1
        adc tmp2
        sta u16+1
        jmp @a
@r:     rts

; ============================================================================
; Turning the world: one step of p += q x ang ; q -= p x ang
; (the math unit holds ang in A, signed multiplies: set by set_ang)
; ============================================================================
set_ang:
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        lda ang
        sta MATH_A_LO
        lda ang+1
        sta MATH_A_HI
        rts

; 16-bit p (zero page at X) and q (at Y)
rot16:  lda 0,y
        sta MATH_B_LO
        lda 1,y
        sta MATH_B_HI           ; go: q x ang
        lda MATH_R1             ; (rounded, not cut: the half left over goes into the carry;
        asl                     ;  cutting pulled everything a little nearer at every turn)
        lda 0,x
        adc MATH_R2             ; (>> 16: the top two bytes)
        sta 0,x
        lda 1,x
        adc MATH_R3
        sta 1,x
        lda 0,x
        sta MATH_B_LO
        lda 1,x
        sta MATH_B_HI           ; go: p (new) x ang
        lda MATH_R1             ; (rounded: a borrow when the half left over is NOT there)
        eor #$80
        asl
        lda 0,y
        sbc MATH_R2
        sta 0,y
        lda 1,y
        sbc MATH_R3
        sta 1,y
        rts

; 24-bit p (at X, its fraction just below it) and q (at Y, the same): kept to 1/256
rot24:  lda 0,y
        sta m24
        lda 1,y
        sta m24+1
        lda 2,y
        sta m24+2
        jsr mul24               ; d = q x ang (24.8)
        dex                     ; p += d (from its fraction up)
        clc
        lda 0,x
        adc d24f
        sta 0,x
        inx
        lda 0,x
        adc d24
        sta 0,x
        lda 1,x
        adc d24+1
        sta 1,x
        lda 2,x
        adc d24+2
        sta 2,x
        sta m24+2
        lda 0,x
        sta m24
        lda 1,x
        sta m24+1
        jsr mul24               ; d = p (new) x ang
        dey                     ; q -= d
        sec
        lda 0,y
        sbc d24f
        sta 0,y
        iny
        lda 0,y
        sbc d24
        sta 0,y
        lda 1,y
        sbc d24+1
        sta 1,y
        lda 2,y
        sbc d24+2
        sta 2,y
        rts

; d24.d24f = (m24 x ang) >> 16, with 8 bits of fraction:
; (top 16 bits x ang) >> 8 + (low byte x ang) >> 16
mul24:  lda m24+1
        sta MATH_B_LO
        lda m24+2
        sta MATH_B_HI
        lda MATH_R0
        sta d24f
        lda MATH_R1
        sta d24
        lda MATH_R2
        sta d24+1
        lda MATH_R3
        sta d24+2
        lda m24
        sta MATH_B_LO
        lda #0
        sta MATH_B_HI
        clc
        lda MATH_R1
        adc d24f
        sta d24f
        lda MATH_R2
        adc d24
        sta d24
        lda MATH_R3
        adc d24+1
        sta d24+1
        lda MATH_R3
        and #$80
        beq :+
        lda #$FF
:       adc d24+2
        sta d24+2
        rts

; ---- Easing the turns ---------------------------------------------------------
; The stick says how fast you WANT to turn; the rate you fly (rot_r, rot_p, rot_y)
; moves towards it by a fixed step a 60th of a second (x dt): a steady angular
; acceleration, so a turn builds up and dies away instead of starting and stopping
; at once. Roll and pitch: 3 a 60th (full rate, 64, in about a third of a second);
; yaw (half as fast to start with): 2. Small stick movements (fine aiming) arrive
; in a frame or two. The docking computer isn't eased: it sets the rates itself.
rot_r   = $8752                 ; (3) roll, pitch, yaw as flown (the order of roll_in..yaw_in)
ease_turn:
        ldx #2
@l:     ldy dt                  ; tmp = the step x dt
        lda #0
:       clc
        adc ease_step,x
        dey
        bne :-
        sta tmp
        lda roll_in,x           ; the stick's rate (signed): +$80 makes a signed compare unsigned
        eor #$80
        sta tmp2
        lda rot_r,x
        eor #$80
        cmp tmp2
        beq @set
        bcs @down
        adc tmp                 ; (C = 0) up by a step ...
        cmp tmp2
        bcc @set
        lda tmp2                ; ... not past the stick
        jmp @set
@down:  sbc tmp                 ; (C = 1) down by a step ...
        cmp tmp2
        bcs @set
        lda tmp2                ; ... not past the stick
@set:   eor #$80
        sta rot_r,x
        sta roll_in,x
        dex
        bpl @l
        rts
ease_step: .byte 3, 3, 2        ; roll, pitch, yaw

; ---- This frame's three angles (x 16 for the math unit): rate x factor x dt ----------
angR    = $8708                 ; (2 each) roll, pitch, yaw
angP    = $870A
angY    = $870C
turn_misc:
        lda roll_in
        ldy #24                 ; (roll: the quickest)
        jsr rate_ang
        sta angR
        stx angR+1
        lda pitch_in
        ldy #16
        jsr rate_ang
        sta angP
        stx angP+1
        lda yaw_in
        ldy #16
        jsr rate_ang
        sta angY
        stx angY+1
        ldx #vel                ; your velocity stays put in the world: it turns too
        jsr turn_v
        ldx #lightv             ; and so does the light
        jmp turn_v

; A (signed rate) x Y x dt -> A low, X high
rate_ang:
        sta MATH_A_LO
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx MATH_A_HI
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        tya
        ldx dt
        cpx #1
        beq @b
        asl                     ; (dt 2: x 2; dt 3: x 3)
        cpx #2
        beq @b
        sty tmp
        clc
        adc tmp
@b:     sta MATH_B_LO
        lda #0
        sta MATH_B_HI
        lda MATH_R0
        ldx MATH_R1
        rts

; Turn a 16-bit vector (x, y, z at zero page X, X+2, X+4) with the frame's angles
turn_v: stx tmp4
        lda angR
        ora angR+1
        beq @p
        lda angR
        sta ang
        lda angR+1
        sta ang+1
        jsr set_ang
        lda tmp4                ; roll: p = y, q = x
        tay
        clc
        adc #2
        tax
        jsr rot16
@p:     lda angP
        ora angP+1
        beq @y
        lda angP
        sta ang
        lda angP+1
        sta ang+1
        jsr set_ang
        lda tmp4                ; pitch: p = z, q = y
        clc
        adc #2
        tay
        adc #2
        tax
        jsr rot16
@y:     lda angY
        ora angY+1
        beq @r
        lda angY
        sta ang
        lda angY+1
        sta ang+1
        jsr set_ang
        lda tmp4                ; yaw: p = z, q = x
        tay
        clc
        adc #4
        tax
        jsr rot16
@r:     rts

; Turn the object being worked on: its place (24 bits) and its three arrows
turn_w: lda angR
        ora angR+1
        beq @p
        lda angR
        sta ang
        lda angR+1
        sta ang+1
        jsr set_ang
        ldx #wy
        ldy #wx
        jsr rot24
        ldx #wsy
        ldy #wsx
        jsr rot16
        ldx #wry
        ldy #wrx
        jsr rot16
        ldx #wny
        ldy #wnx
        jsr rot16
@p:     lda angP
        ora angP+1
        beq @y
        lda angP
        sta ang
        lda angP+1
        sta ang+1
        jsr set_ang
        ldx #wz
        ldy #wy
        jsr rot24
        ldx #wsz
        ldy #wsy
        jsr rot16
        ldx #wrz
        ldy #wry
        jsr rot16
        ldx #wnz
        ldy #wny
        jsr rot16
@y:     lda angY
        ora angY+1
        beq @r
        lda angY
        sta ang
        lda angY+1
        sta ang+1
        jsr set_ang
        ldx #wz
        ldy #wx
        jsr rot24
        ldx #wsz
        ldy #wsx
        jsr rot16
        ldx #wrz
        ldy #wrx
        jsr rot16
        ldx #wnz
        ldy #wnx
        jsr rot16
@r:     rts

; ---- An object's place and arrows: in and out of the work area --------------------
load_w: ldx obj
.repeat WSIZE, k
        lda OBJW + k * MAXOBJ,x
        sta W + k
.endrepeat
        rts
store_w:
        ldx obj
.repeat WSIZE, k
        lda W + k
        sta OBJW + k * MAXOBJ,x
.endrepeat
        rts

; ============================================================================
; The objects: turn with the world, move past us, steer themselves
; ============================================================================
update_objects:
        lda #0
        sta fire_on
        ldx #0
@o:     stx obj
        lda O_TYPE,x
        bne :+
        jmp @next
:       jsr load_w
        lda state               ; (the world turns and moves only while flying)
        cmp #S_PLAY
        beq :+
        cmp #S_DEAD
        bne @own
:       jsr turn_w
        ldx #0                  ; we moved: everything moves the other way
        ldy #wx
        jsr sub_disp
        ldx #1
        ldy #wy
        jsr sub_disp
        ldx #2
        ldy #wz
        jsr sub_disp
@own:   ldx obj
        lda O_TYPE,x
        cmp #T_PLANET
        bne :+
        jsr planet_logic
        jmp @keep
:       cmp #T_PIRATE
        bne @np
        jsr pirate
        jmp @mv
@np:    cmp #T_STATION
        bne @demo
        lda #4                  ; the station turns slowly round its axis
        sta O_ROLL,x
        lda #0
        sta O_PITCH,x
        jsr station_logic
        jmp @mv
@demo:  cmp #T_CARGO
        bne :+
        jsr cargo_logic
        jmp @mv
:       lda #3                  ; the title's ship shows itself off
        sta O_ROLL,x
        lda #5
        sta O_PITCH,x
@mv:    jsr own_turn
        jsr own_move
        lda obj
        cmp tidy_i
        bne :+
        jsr tidy
:
@keep:  jsr store_w
@next:  ldx obj
        inx
        cpx #MAXOBJ
        beq :+
        jmp @o
:       inc tidy_i              ; the next one's arrows next time
        lda tidy_i
        and #MAXOBJ - 1
        sta tidy_i
        rts

; the place (24 bits at Y) -= disp[X] (signed)
sub_disp:
        lda disp,x
        sta tmp
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx tmp2
        sec
        lda 0,y
        sbc tmp
        sta 0,y
        lda 1,y
        sbc tmp2
        sta 1,y
        lda 2,y
        sbc tmp2
        sta 2,y
        rts

; ---- Its own turn (rates O_PITCH, O_ROLL: x 16 x dt) --------------------------------
own_turn:
        ldx obj
        lda O_PITCH,x
        beq @roll
        ldy #16
        jsr rate_ang
        sta ang
        stx ang+1
        jsr set_ang
        ldx #wnx                ; pitch: the nose towards the roof
        ldy #wrx
        jsr rot16
        ldx #wny
        ldy #wry
        jsr rot16
        ldx #wnz
        ldy #wrz
        jsr rot16
@roll:  ldx obj
        lda O_ROLL,x
        beq @r
        ldy #16
        jsr rate_ang
        sta ang
        stx ang+1
        jsr set_ang
        ldx #wrx                ; roll: the roof towards the right wing
        ldy #wsx
        jsr rot16
        ldx #wry
        ldy #wsy
        jsr rot16
        ldx #wrz
        ldy #wsz
        jsr rot16
@r:     rts

; ---- Its own move: place += NOSE x speed x dt ---------------------------------------
own_move:
        ldx obj
        lda O_SPD,x
        beq @r
        ldy dt
        sta tmp
        lda #0
@m:     clc
        adc tmp
        dey
        bne @m
        sta tmp                 ; x 4: NOSE x (speed x 4) >> 16 = NOSE x speed / 16384
        lda #0
        asl tmp
        rol
        asl tmp
        rol
        sta MATH_A_HI
        lda tmp
        sta MATH_A_LO
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx #0
@ax:    lda wnx,x
        sta MATH_B_LO
        lda wnx+1,x
        sta MATH_B_HI
        stx tmp
        txa                     ; (axis x 4: the place's bytes)
        asl
        tay
        clc
        lda MATH_R2
        adc wx,y
        sta wx,y
        lda MATH_R3
        adc wx+1,y
        sta wx+1,y
        lda MATH_R3
        and #$80
        beq :+
        lda #$FF
:       adc wx+2,y
        sta wx+2,y
        ldx tmp
        inx
        inx
        cpx #6
        bne @ax
@r:     rts

; ---- Is the object's place small enough for 16-bit work (|x|, |y|, |z| < 16384)? ---
; C = 0: yes
near16: ldx #0
@a:     lda wx+1,x
        clc
        adc #$40                ; (-16384..16383: the high byte $C0..$3F -> $00..$7F)
        bmi @no
        lda wx+1,x
        and #$80
        beq :+
        lda #$FF
:       cmp wx+2,x              ; the top byte must be the sign
        bne @no
        inx
        inx
        inx
        inx
        cpx #12
        bne @a
        clc
        rts
@no:    sec
        rts

; ---- A pirate: steer towards you, shoot when lined up, break away when close --------
pirate: ldx obj
        lda O_FIRE,x            ; its gun cools
        sec
        sbc dt
        bcs :+
        lda #0
:       sta O_FIRE,x
        lda O_AI,x              ; breaking away: count down
        beq @where
        sec
        sbc dt
        bcs :+
        lda #0
:       sta O_AI,x
@where: ; where you are (-place), 16 bits: as it is if near, else / 256
        jsr near16
        bcs @far
        ldx #0
        ldy #0
@n1:    sec
        lda #0
        sbc wx,x
        sta u16,y
        lda #0
        sbc wx+1,x
        sta u16+1,y
        inx
        inx
        inx
        inx
        iny
        iny
        cpy #6
        bne @n1
        lda #0
        sta tmp4                ; near
        jmp @dots
@far:   ldx #0
        ldy #0
@n2:    sec
        lda #0
        sbc wx+1,x
        sta u16,y
        lda #0
        sbc wx+2,x
        sta u16+1,y
        inx
        inx
        inx
        inx
        iny
        iny
        cpy #6
        bne @n2
        lda #1
        sta tmp4
@dots:  ldx #wsx                ; you, seen from the pirate: along its side, roof, nose
        jsr dot_u
        sta ai_s
        stx ai_s+1
        ldx #wrx
        jsr dot_u
        sta ai_r
        stx ai_r+1
        ldx #wnx
        jsr dot_u
        sta ai_n
        stx ai_n+1
        ldx obj
        lda O_AI,x
        beq @steer
        ldx #ai_s               ; breaking away: steer AWAY from you
        jsr neg16
        ldx #ai_r
        jsr neg16
        ldx #ai_n
        jsr neg16
@steer: ; m = the biggest of |s|, |r|, |n| (at least 1)
        ldx #ai_s
        jsr abs16
        sta w16
        stx w16+1
        ldx #ai_r
        jsr abs16
        jsr max_w
        ldx #ai_n
        jsr abs16
        jsr max_w
        lda w16
        ora w16+1
        bne :+
        inc w16
:       ; the turn rates: pitch = r x top / m, roll = s x top / m (x the sign of r)
        lda wave
        asl
        asl
        clc
        adc #20
        cmp #44
        bcc :+
        lda #44
:       sta tmp3                ; its top turn rate (better pilots each wave)
        ldx #ai_r
        jsr scale_rate
        ldy ai_n+1              ; you're behind it: pull round as hard as it can
        bpl :+
        lda tmp3
        bit ai_r+1
        bpl :+
        eor #$FF
        clc
        adc #1
:       ldx obj
        sta O_PITCH,x
        ldx #ai_s
        jsr scale_rate
        bit ai_r+1              ; (you're below it: roll the other way, belly to you)
        bpl :+
        eor #$FF
        clc
        adc #1
:       ldx obj
        sta O_ROLL,x
        ; lined up, near, not breaking away, the gun cool: fire
        lda tmp4
        bne @close
        lda O_AI,x
        bne @close
        lda ai_n+1
        bmi @close
        cmp #>1200              ; (n is a quarter of the distance: 4800 units)
        bcs @close
        lda ai_n                ; n / 16 -> u16 (the cone: about 3.6 degrees each way)
        sta u16
        lda ai_n+1
        ldx #4
:       lsr
        ror u16
        dex
        bne :-
        sta u16+1
        ldx #ai_s
        jsr abs16
        jsr below_u
        bcs @close
        ldx #ai_r
        jsr abs16
        jsr below_u
        bcs @close
        ldx obj
        lda O_FIRE,x
        bne @close
        jsr rnd                 ; (its next shot: sooner each wave)
        and #31
        clc
        adc #50
        sec
        sbc wave
        sbc wave
        sta O_FIRE,x
        inx
        stx fire_on
        lda #10                 ; you're hit
        jsr damage
@close: lda tmp4                ; (far away: nothing more)
        bne @r
        ; rammed? (within 80 units on every axis: you both take it)
        ldx #ai_s
        jsr abs16
        jsr small20
        bcs @brk
        ldx #ai_r
        jsr abs16
        jsr small20
        bcs @brk
        ldx #ai_n
        jsr abs16
        jsr small20
        bcs @brk
        lda #80
        jsr damage
        ldx obj
        jmp destroy
@brk:   ; too close (n < 100: 400 units) and in front: break away for a second and a half
        ldx obj
        lda O_AI,x
        bne @r
        lda ai_n+1
        bne @r
        lda ai_n
        cmp #100
        bcs @r
        lda #90
        sta O_AI,x
@r:     rts
; C = 0 if A:X < 20
small20:
        cpx #0
        bne @n
        cmp #20
        rts
@n:     sec
        rts

; A:X = (u16, v16, w16) . the arrow at zero page X, >> 16
dot_u:  lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        ldy #0
@t:     lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda u16,y
        sta MATH_B_LO
        lda u16+1,y
        sta MATH_B_HI
        inx
        inx
        iny
        iny
        cpy #6
        bne @t
        lda MATH_R2
        ldx MATH_R3
        rts

neg16:  sec
        lda #0
        sbc 0,x
        sta 0,x
        lda #0
        sbc 1,x
        sta 1,x
        rts
; A:X = |the 16-bit number at zero page X|
abs16:  lda 1,x
        bpl @p
        sec
        lda #0
        sbc 0,x
        pha
        lda #0
        sbc 1,x
        tax
        pla
        rts
@p:     lda 0,x
        pha
        lda 1,x
        tax
        pla
        rts
; w16 = max(w16, A:X)
max_w:  cpx w16+1
        bcc @r
        bne @s
        cmp w16
        bcc @r
@s:     sta w16
        stx w16+1
@r:     rts
; C = 1 if A:X >= u16
below_u:
        cpx u16+1
        bne @r
        cmp u16
@r:     rts
; A = (the number at zero page X) x tmp3 / w16, signed, within +-tmp3
scale_rate:
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        lda tmp3
        sta MATH_A_LO
        lda #0
        sta MATH_A_HI
        lda 0,x
        sta MATH_B_LO
        lda 1,x
        sta MATH_B_HI           ; go
        lda MATH_R0
        sta t32
        lda MATH_R1
        sta t32+1
        lda MATH_R2
        sta t32+2
        lda MATH_R3
        sta t32+3
        lda #MATH_DIV | MATH_SIGNED
        sta MATH_MODE
        lda t32
        sta MATH_A_LO
        lda t32+1
        sta MATH_A_HI
        lda t32+2
        sta MATH_AH_LO
        lda t32+3
        sta MATH_AH_HI
        lda w16
        sta MATH_B_LO
        lda w16+1
        sta MATH_B_HI           ; go
        lda MATH_R0
        rts

; ============================================================================
; Straighten an object's arrows (they drift a little with every turn): the nose
; back to length 1, the roof square to it and length 1, the side = roof x nose.
; Length: v x (3 - |v|^2) / 2 (one step of Newton's method: |v| is nearly 1).
; ============================================================================
tidy:   ldx #wnx
        jsr unit
        ; roof -= (roof . nose) nose
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        ldx #0
@d:     lda wrx,x
        sta MATH_A_LO
        lda wrx+1,x
        sta MATH_A_HI
        lda wnx,x
        sta MATH_B_LO
        lda wnx+1,x
        sta MATH_B_HI
        inx
        inx
        cpx #6
        bne @d
        jsr r_shr14
        lda u16
        sta MATH_A_LO
        lda u16+1
        sta MATH_A_HI
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx #0
@s:     lda wnx,x
        sta MATH_B_LO
        lda wnx+1,x
        sta MATH_B_HI
        stx tmp
        jsr r_shr14
        ldx tmp
        sec
        lda wrx,x
        sbc u16
        sta wrx,x
        lda wrx+1,x
        sbc u16+1
        sta wrx+1,x
        inx
        inx
        cpx #6
        bne @s
        ldx #wrx
        jsr unit
        ; side = roof x nose
        ldx #wry
        ldy #wnz
        lda #wrz
        sta tmp3
        lda #wny
        jsr cross1
        lda u16
        sta wsx
        lda u16+1
        sta wsx+1
        ldx #wrz
        ldy #wnx
        lda #wrx
        sta tmp3
        lda #wnz
        jsr cross1
        lda u16
        sta wsy
        lda u16+1
        sta wsy+1
        ldx #wrx
        ldy #wny
        lda #wry
        sta tmp3
        lda #wnx
        jsr cross1
        lda u16
        sta wsz
        lda u16+1
        sta wsz+1
        rts

; u16 = (X x Y - tmp3 x A) >> 14   (all zero page 16-bit numbers)
cross1: sta tmp2
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda 0,y
        sta MATH_B_LO
        lda 1,y
        sta MATH_B_HI
        ldx tmp2                ; - tmp3 x A: (-A) x tmp3
        sec
        lda #0
        sbc 0,x
        sta v16
        lda #0
        sbc 1,x
        sta v16+1
        ldx tmp3
        lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda v16
        sta MATH_B_LO
        lda v16+1
        sta MATH_B_HI
; u16 = RESULT >> 14
r_shr14:
        lda MATH_R1
        asl
        sta t32
        lda MATH_R2
        rol
        sta u16
        lda MATH_R3
        rol
        sta u16+1
        asl t32
        rol u16
        rol u16+1
        rts

; the arrow at zero page X (x, y, z) -> length 1 (16384)
unit:   stx tmp3
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        ldy #3
@q:     lda 0,x
        sta MATH_A_LO
        sta MATH_B_LO
        lda 1,x
        sta MATH_A_HI
        sta MATH_B_HI
        inx
        inx
        dey
        bne @q
        ; |v|^2 x 4096 = RESULT >> 16; f = (3 x 4096 - that) x 2
        sec
        lda #<(3 * 4096)
        sbc MATH_R2
        sta tmp
        lda #>(3 * 4096)
        sbc MATH_R3
        asl tmp
        rol
        sta MATH_A_HI
        lda tmp
        sta MATH_A_LO
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx tmp3
        ldy #3
@m:     lda 0,x
        sta MATH_B_LO
        lda 1,x
        sta MATH_B_HI
        stx tmp
        sty tmp2
        jsr r_shr14
        ldx tmp
        ldy tmp2
        lda u16
        sta 0,x
        lda u16+1
        sta 1,x
        inx
        inx
        dey
        bne @m
        rts

; ============================================================================
; Particles: dust (shows your speed) and debris
; ============================================================================
update_parts:
        ldx #0
@p:     stx vi
        lda P_K,x
        bne :+
        jmp @next
:       jsr load_pk
        lda state
        cmp #S_TITLE
        beq @own
        ldx #pkx
        jsr turn_v
        ldx #0                  ; we moved: it moves the other way
        jsr pk_disp
        ldx #1
        jsr pk_disp
        ldx #2
        jsr pk_disp
@own:   ldx vi
        lda P_K,x
        cmp #2
        bne @dust
        ; debris: its own velocity, a short life
        lda P_VX,x
        ldy #pkx - pk
        jsr pk_add
        lda P_VY,x
        ldy #pky - pk
        jsr pk_add
        lda P_VZ,x
        ldy #pkz - pk
        jsr pk_add
        lda P_L,x
        sec
        sbc dt
        bcs :+
        lda #0
:       sta P_L,x
        bne @st
        sta P_K,x
        jmp @next
@dust:  ; dust gone behind, too far, or off to a side: a new speck somewhere ahead
        lda pkz+1
        bmi @new
        cmp #>3200
        bcs @new
        bne :+
        lda pkz
        cmp #32
        bcc @new
:       ldx #pkx
        jsr abs16
        cpx #>2400
        bcs @new
        ldx #pky
        jsr abs16
        cpx #>2400
        bcc @st
@new:   jsr new_dust
@st:    jsr store_pk
@next:  ldx vi
        inx
        cpx #NPART
        beq :+
        jmp @p
:       rts

load_pk:
        lda P_XL,x
        sta pkx
        lda P_XH,x
        sta pkx+1
        lda P_YL,x
        sta pky
        lda P_YH,x
        sta pky+1
        lda P_ZL,x
        sta pkz
        lda P_ZH,x
        sta pkz+1
        rts
store_pk:
        ldx vi
        lda pkx
        sta P_XL,x
        lda pkx+1
        sta P_XH,x
        lda pky
        sta P_YL,x
        lda pky+1
        sta P_YH,x
        lda pkz
        sta P_ZL,x
        lda pkz+1
        sta P_ZH,x
        rts
; pk[X] -= disp[X]
pk_disp:
        txa
        asl
        tay
        lda disp,x
        sta tmp
        and #$80
        beq :+
        lda #$FF
:       sta tmp2
        sec
        lda pk,y
        sbc tmp
        sta pk,y
        lda pk+1,y
        sbc tmp2
        sta pk+1,y
        rts
; pk[Y] += A (signed) x dt
pk_add: sta tmp
        lda dt
        sta tmp2
@l:     ldx #0
        lda tmp
        bpl :+
        dex
:       clc
        adc pk,y
        sta pk,y
        txa
        adc pk+1,y
        sta pk+1,y
        dec tmp2
        bne @l
        ldx vi
        rts

; a new speck of dust ahead of you (or behind, flying backwards)
new_dust:
        jsr rnd
        sta pkx
        jsr rnd
        and #7
        sec
        sbc #4
        sta pkx+1               ; -1024..1023
        jsr rnd
        sta pky
        jsr rnd
        and #7
        sec
        sbc #4
        sta pky+1
        jsr rnd
        sta pkz
        lda vel+5
        bmi @near
        jsr rnd
        and #7
        clc
        adc #4                  ; 1024..3071
        sta pkz+1
        rts
@near:  lda #0
        sta pkz+1
        lda pkz
        ora #64
        sta pkz
        rts

; debris: 16 pieces from the place (pkx, pky, pkz), flying apart
burst:  lda #16
        sta tmp3
        ldx #0
@f:     lda P_K,x
        cmp #2
        beq @n                  ; (dust may be taken; debris kept)
        lda #2
        sta P_K,x
        lda pkx
        sta P_XL,x
        lda pkx+1
        sta P_XH,x
        lda pky
        sta P_YL,x
        lda pky+1
        sta P_YH,x
        lda pkz
        sta P_ZL,x
        lda pkz+1
        sta P_ZH,x
        jsr rnd
        and #15
        sec
        sbc #8
        sta P_VX,x
        jsr rnd
        and #15
        sec
        sbc #8
        sta P_VY,x
        jsr rnd
        and #15
        sec
        sbc #8
        sta P_VZ,x
        jsr rnd
        and #63
        clc
        adc #60
        sta P_L,x
        dec tmp3
        beq @r
@n:     inx
        cpx #NPART
        bne @f
@r:     rts

; ---- Far stars: only turn ----------------------------------------------------------
update_stars:
        ldx #0
@s:     stx vi
        lda S_XL,x
        sta pkx
        lda S_XH,x
        sta pkx+1
        lda S_YL,x
        sta pky
        lda S_YH,x
        sta pky+1
        lda S_ZL,x
        sta pkz
        lda S_ZH,x
        sta pkz+1
        ldx #pkx
        jsr turn_v
        ldx vi
        lda pkx
        sta S_XL,x
        lda pkx+1
        sta S_XH,x
        lda pky
        sta S_YL,x
        lda pky+1
        sta S_YH,x
        lda pkz
        sta S_ZL,x
        lda pkz+1
        sta S_ZH,x
        inx
        cpx #NSTAR
        bne @s
        rts

init_stars:                     ; random directions, all about 12000-16000 long
        ldx #0
@s:     stx vi
        jsr rnd
        sta S_XL,x
        jsr rnd
        and #$3F
        sec
        sbc #$20
        sta S_XH,x
        jsr rnd
        sta S_YL,x
        jsr rnd
        and #$3F
        sec
        sbc #$20
        sta S_YH,x
        jsr rnd
        sta S_ZL,x
        jsr rnd
        and #$3F
        sec
        sbc #$20
        sta S_ZH,x
        ldx vi
        inx
        cpx #NSTAR
        bne @s
        rts

; ============================================================================
; Drawing points: stars, dust, debris
; ============================================================================
; project (pkx, pky, pkz) (z > 0): u16 = 160 + x 160 / z, v16 = 88 - y 160 / z;
; C = 1 if it isn't on the picture
proj_pk:
        lda pkz+1
        bmi @off
        bne :+
        lda pkz
        cmp #NEAR
        bcc @off
:       ldx #pkx
        jsr persp               ; -> u16 = x 160 / z
        clc
        lda u16
        adc #160
        sta lx0
        lda u16+1
        adc #0
        sta lx0+1
        bne @hi
        jmp @y
@hi:    cmp #1
        bne @off
        lda lx0
        cmp #64
        bcs @off
@y:     lda lx0+1
        bmi @off
        ldx #pky
        jsr persp
        sec
        lda #88
        sbc u16
        sta ly0
        lda #0
        sbc u16+1
        bne @off
        lda ly0
        cmp #VIEW_H
        bcs @off
        clc
        rts
@off:   sec
        rts

; u16 = (the number at zero page X) x 160 / pkz, held within +-16000
persp:  lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda pkz
        sta w16
        lda pkz+1
        sta w16+1
; u16 = A x 160 / w16 (signed; w16 > 0), held within +-16000
persp_w:
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        lda #160
        sta MATH_B_LO
        lda #0
        sta MATH_B_HI           ; go
        lda MATH_R0
        sta t32
        lda MATH_R1
        sta t32+1
        lda MATH_R2
        sta t32+2
        lda MATH_R3
        sta t32+3
        lda #MATH_DIV | MATH_SIGNED
        sta MATH_MODE
        lda t32
        sta MATH_A_LO
        lda t32+1
        sta MATH_A_HI
        lda t32+2
        sta MATH_AH_LO
        lda t32+3
        sta MATH_AH_HI
        lda w16
        sta MATH_B_LO
        lda w16+1
        sta MATH_B_HI           ; go
        lda MATH_R0
        sta u16
        lda MATH_R1
        sta u16+1
        bit MATH_STATUS
        bmi @big
        lda u16+1               ; within +-16000 ($3E80)?
        bmi @neg
        cmp #$3E
        bcc @r
@pmax:  lda #<16000
        sta u16
        lda #>16000
        sta u16+1
@r:     lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        rts
@neg:   cmp #$C2
        bcs @r
@nmax:  lda #<-16000
        sta u16
        lda #>-16000
        sta u16+1
        jmp @r
@big:   lda t32+3               ; (too big: the sign of the product)
        bmi @nmax
        jmp @pmax

; plot one pixel of color A at (lx0, ly0) on the picture being drawn
plot:   pha
        ldy ly0
        clc
        lda YLO,y
        adc lx0
        sta VID_ADDR_L
        lda YHI,y
        adc lx0+1
        adc bufhi
        sta VID_ADDR_M
        lda #STEP1
        adc #0
        sta VID_ADDR_H
        pla
        sta VID_DATA
        rts

draw_stars:
        ldx #0
@s:     stx vi
        lda S_ZH,x
        bmi @n                  ; (behind you)
        sta pkz+1
        lda S_ZL,x
        sta pkz
        lda S_XL,x
        sta pkx
        lda S_XH,x
        sta pkx+1
        lda S_YL,x
        sta pky
        lda S_YH,x
        sta pky+1
        jsr proj_pk
        bcs @n
        lda vi
        and #3
        clc
        adc #PAL_FIRST + HUE_STEEL * 16 + 8
        jsr plot
@n:     ldx vi
        inx
        cpx #NSTAR
        bne @s
        rts

draw_parts:
        ldx #0
@p:     stx vi
        lda P_K,x
        beq @n
        jsr load_pk
        jsr proj_pk
        bcs @n
        ldx vi
        lda P_K,x
        cmp #2
        beq @deb
        lda pkz+1               ; dust: brighter when near
        lsr
        eor #$FF
        clc
        adc #PAL_FIRST + HUE_STEEL * 16 + 15 + 1
        jsr plot
        jmp @n
@deb:   lda P_L,x               ; debris: embers that fade
        lsr
        lsr
        lsr
        cmp #16
        bcc :+
        lda #15
:       ora #PAL_FIRST + HUE_EMBER * 16
        pha
        jsr plot
        pla                     ; (two pixels: a little bigger)
        sta VID_DATA
@n:     ldx vi
        inx
        cpx #NPART
        bne @p
        rts

; ============================================================================
; Drawing the objects, far ones first
; ============================================================================
draw_objects:
        ldx #0                  ; the list: every object, by depth (the place's top 16 bits)
        stx ndraw
@l:     lda O_TYPE,x
        beq @nx
        lda OBJW + (wz + 1 - W) * MAXOBJ,x ; (wz+1, wz+2)
        sta O_KEYL,x
        lda OBJW + (wz + 2 - W) * MAXOBJ,x
        sta O_KEYH,x
        ldy ndraw
        txa
        sta O_ORD,y
        inc ndraw
@nx:    lda #0
        sta O_CON,x
        inx
        cpx #MAXOBJ
        bne @l
        ; sort: far (big z) first (insertion sort: a few objects)
        ldx #1
@i:     cpx ndraw
        bcs @drw
        lda O_ORD,x
        sta tmp
        txa
        tay
@j:     dey
        bmi @put
        lda O_ORD,y
        sta tmp2
        stx tmp3
        ldx tmp2                ; the one before: nearer than ours? (signed 16)
        lda O_KEYL,x
        ldx tmp
        cmp O_KEYL,x
        ldx tmp2
        lda O_KEYH,x
        ldx tmp
        sbc O_KEYH,x
        bvc :+
        eor #$80
:       php
        ldx tmp3
        plp
        bpl @put                ; (it is farther or as far: stop)
        lda tmp2
        sta O_ORD+1,y
        jmp @j
@put:   iny                     ; (from the top, Y = $FF: O_ORD+1,y would be 255 bytes on)
        lda tmp
        sta O_ORD,y
        inx
        jmp @i
@drw:   lda #0
        sta vi
@d:     lda vi
        cmp ndraw
        beq @r
        tay
        lda O_ORD,y
        sta obj
        jsr load_w
        ldx obj
        lda O_TYPE,x
        cmp #T_PLANET
        bne :+
        jsr draw_planet
        jmp :++
:       jsr draw_obj
        ldx obj                 ; the station, while flying: its guide beam
        lda O_TYPE,x
        cmp #T_STATION
        bne :+
        lda state
        cmp #S_PLAY
        bne :+
        jsr guide_beam
:       inc vi
        jmp @d
@r:     rts

; ---- One object -------------------------------------------------------------------
draw_obj:
        jsr near16
        bcc @near
        jmp far_dot
@near:  ldx obj
        lda O_SHAPE,x
        sta shp
        tay
        ; behind, or off to a side, whole? (z + r < NEAR; |x| - r > z; |y| - r > z x 0.6)
        clc
        lda wz
        adc SH_RAD_L,y
        sta u16
        lda wz+1
        adc SH_RAD_H,y
        bpl :+
        rts
:
        bne :+
        lda u16
        cmp #NEAR
        bcc @out
:       ldx #wx
        jsr abs16
        sec
        sbc SH_RAD_L,y
        sta u16
        txa
        sbc SH_RAD_H,y
        sta u16+1
        bmi @in1
        lda wz                  ; u16 > z: off the side
        cmp u16
        lda wz+1
        sbc u16+1
        bvc :+
        eor #$80
:       bmi @out
@in1:   ldx #wy
        jsr abs16
        sec
        sbc SH_RAD_L,y
        sta u16
        txa
        sbc SH_RAD_H,y
        sta u16+1
        bmi @in2
        lda wz+1                ; z x 0.6 ~ z / 2 + z / 8
        cmp #$80
        ror
        sta v16+1
        lda wz
        ror
        sta v16
        lda v16+1
        cmp #$80
        ror
        sta w16+1
        lda v16
        ror
        sta w16
        lda w16+1
        cmp #$80
        ror
        sta w16+1
        lda w16
        ror
        sta w16
        lda w16+1
        cmp #$80
        ror
        sta w16+1
        lda w16
        ror
        clc
        adc v16
        sta v16
        lda w16+1
        adc v16+1
        sta v16+1
        lda v16
        cmp u16
        lda v16+1
        sbc u16+1
        bvc :+
        eor #$80
:       bmi @out
@in2:   jmp draw_3d
@out:   rts

; a far object: a dot where its middle is (the place / 256)
far_dot:
        lda wz+2
        bmi @r
        lda wx+1
        sta pkx
        lda wx+2
        sta pkx+1
        lda wy+1
        sta pky
        lda wy+2
        sta pky+1
        lda wz+1
        sta pkz
        lda wz+2
        sta pkz+1
        jsr proj_pk
        bcs @r
        lda #PAL_FIRST + HUE_STEEL * 16 + 15
        jmp plot
@r:     rts

; ---- The 3D: corners turned, moved, projected; faces lit and filled -----------------
draw_3d:
        ldy shp
        lda SH_NV,y
        sta nv
        lda SH_NF,y
        sta nf
.macro SHP field, zp
        lda .ident(.concat("SH_", field, "_L")),y
        sta zp
        lda .ident(.concat("SH_", field, "_H")),y
        sta zp+1
.endmacro
        SHP "VX", vx_p
        SHP "VY", vy_p
        SHP "VZ", vz_p
        SHP "FN", fn_p
        SHP "FH", fh_p
        SHP "FI", fi_p
        ; the eye in the object's frame: eye_i = -(place . arrow_i) >> 14
        lda wx
        sta u16
        lda wx+1
        sta u16+1
        lda wy
        sta v16
        lda wy+1
        sta v16+1
        lda wz
        sta w16
        lda wz+1
        sta w16+1
        ldx #wsx
        jsr dot14
        ldx #eye
        jsr neg_u_to
        ldx #wrx
        jsr dot14
        ldx #eye+2
        jsr neg_u_to
        ldx #wnx
        jsr dot14
        ldx #eye+4
        jsr neg_u_to
        ; the light in the object's frame (127 = 1.0)
        ldx #0
@lt:    lda lightv,x
        sta u16,x
        inx
        cpx #6
        bne @lt
        ldx #wsx
        jsr dot14
        jsr u_to_byte
        sta lm
        ldx #wrx
        jsr dot14
        jsr u_to_byte
        sta lm+1
        ldx #wnx
        jsr dot14
        jsr u_to_byte
        sta lm+2
        ; every corner: view = place + (vx side + vy roof + vz nose) >> 14, then projected
        lda #0
        sta fidx
@v:     ldy fidx
        lda (vx_p),y            ; the corner (16 bits: low bytes, then nv on the high)
        sta u16
        lda (vy_p),y
        sta v16
        lda (vz_p),y
        sta w16
        tya
        clc
        adc nv
        tay
        lda (vx_p),y
        sta u16+1
        lda (vy_p),y
        sta v16+1
        lda (vz_p),y
        sta w16+1
        ldx #wsx                ; x
        jsr xf_axis
        ldy fidx
        clc
        lda t32
        adc wx
        sta VXL,y
        lda t32+1
        adc wx+1
        sta VXH,y
        ldx #wsy
        jsr xf_axis
        ldy fidx
        clc
        lda t32
        adc wy
        sta VYL,y
        lda t32+1
        adc wy+1
        sta VYH,y
        ldx #wsz
        jsr xf_axis
        ldy fidx
        clc
        lda t32
        adc wz
        sta VZL,y
        sta pkz
        lda t32+1
        adc wz+1
        sta VZH,y
        sta pkz+1
        bmi @near               ; too near (or behind): the whole object is left out
        bne :+
        lda pkz
        cmp #NEAR
        bcc @near
:       lda VXL,y
        sta pkx
        lda VXH,y
        sta pkx+1
        lda VYL,y
        sta pky
        lda VYH,y
        sta pky+1
        ldx #pkx
        jsr persp
        ldy fidx
        clc
        lda u16
        adc #160
        sta SXL,y
        lda u16+1
        adc #0
        sta SXH,y
        ldx #pky
        jsr persp
        ldy fidx
        sec
        lda #88
        sbc u16
        sta SYL,y
        lda #0
        sbc u16+1
        sta SYH,y
        inc fidx
        lda fidx
        cmp nv
        beq @mid
        jmp @v
@near:  rts
@mid:   ; its middle on the screen (where its laser starts)
        lda wx
        sta pkx
        lda wx+1
        sta pkx+1
        lda wy
        sta pky
        lda wy+1
        sta pky+1
        lda wz
        sta pkz
        lda wz+1
        sta pkz+1
        jsr proj_pk
        bcs @faces
        ldx obj
        lda #1
        sta O_CON,x
        lda lx0
        sta O_CXL,x
        lda lx0+1
        sta O_CXH,x
        lda ly0
        sta O_CY,x
@faces: lda #0
        sta fidx
        sta fpos
@f:     ; facing us? n . (eye - corner0) > 0
        ldy fidx
        lda fidx                ; (its normal: 3 bytes)
        asl
        adc fidx
        tay
        lda (fn_p),y
        sta tmp
        iny
        lda (fn_p),y
        sta tmp2
        iny
        lda (fn_p),y
        sta tmp3
        ldy fpos
        iny
        lda (fi_p),y            ; corner 0
        tay
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        lda tmp
        ldx #eye
        jsr nterm_x
        lda tmp2
        ldx #eye+2
        jsr nterm_y
        lda tmp3
        ldx #eye+4
        jsr nterm_z
        lda MATH_R3
        bmi @skip
        ora MATH_R2
        ora MATH_R1
        ora MATH_R0
        beq @skip
        ; its color: the hue's ramp, the shade from the light (n . lm), at least 3
        ldy fidx
        lda (fh_p),y
        and #$30
        cmp #$10
        beq @glow
        cmp #$20
        beq @dark
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        lda tmp
        ldx lm
        jsr s8term
        lda tmp2
        ldx lm+1
        jsr s8term
        lda tmp3
        ldx lm+2
        jsr s8term
        lda MATH_R1
        bmi @dim
        lsr
        lsr
        cmp #5
        bcs :+
@dim:   lda #5
:       cmp #16
        bcc :+
        lda #15
:       sta fcol
        lda (fh_p),y
        and #$0F
        asl
        asl
        asl
        asl
        adc #PAL_FIRST
        adc fcol
        sta fcol
        jmp @fill
@glow:  lda frames
        and #3
        ora #PAL_FIRST + HUE_EMBER * 16 + 12
        sta fcol
        jmp @fill
@dark:  lda #PAL_FIRST + 1
        sta fcol
@fill:  jsr fill_face
@skip:  ldy fpos                ; the next face's corners
        lda (fi_p),y
        sec
        adc fpos
        sta fpos
        inc fidx
        lda fidx
        cmp nf
        beq :+
        jmp @f
:       rts

; one term of n . (eye - corner): A = n's byte, X = eye's axis, Y = the corner
; (the corner's coordinate: low at (list),y, high at (list),y+nv)
nterm_x:
        sta MATH_A_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        lda (vx_p),y
        sta tmp4
        tya
        pha
        clc
        adc nv
        tay
        lda (vx_p),y
        sta gm_tmp
        pla
        tay
        sec
        lda 0,x
        sbc tmp4
        sta MATH_B_LO
        lda 1,x
        sbc gm_tmp
        sta MATH_B_HI
        rts
nterm_y:
        sta MATH_A_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        lda (vy_p),y
        sta tmp4
        tya
        pha
        clc
        adc nv
        tay
        lda (vy_p),y
        sta gm_tmp
        pla
        tay
        sec
        lda 0,x
        sbc tmp4
        sta MATH_B_LO
        lda 1,x
        sbc gm_tmp
        sta MATH_B_HI
        rts
nterm_z:
        sta MATH_A_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        lda (vz_p),y
        sta tmp4
        tya
        pha
        clc
        adc nv
        tay
        lda (vz_p),y
        sta gm_tmp
        pla
        tay
        sec
        lda 0,x
        sbc tmp4
        sta MATH_B_LO
        lda 1,x
        sbc gm_tmp
        sta MATH_B_HI
        rts
; a term A x X (signed bytes)
s8term: sta MATH_A_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        txa
        sta MATH_B_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_B_HI
        rts

; t32 (2 bytes) = (u16 x X.x + v16 x X.y + w16 x X.z) >> 14 for the arrow row at X
; (X: wsx for the x row: side.x, roof.x, nose.x are wsx, wrx, wnx)
xf_axis:
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        lda 0,x                 ; side's component
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda u16
        sta MATH_B_LO
        lda u16+1
        sta MATH_B_HI
        lda 6,x                 ; roof's (wrx = wsx + 6)
        sta MATH_A_LO
        lda 7,x
        sta MATH_A_HI
        lda v16
        sta MATH_B_LO
        lda v16+1
        sta MATH_B_HI
        lda 12,x                ; nose's (wnx = wsx + 12)
        sta MATH_A_LO
        lda 13,x
        sta MATH_A_HI
        lda w16
        sta MATH_B_LO
        lda w16+1
        sta MATH_B_HI
        lda MATH_R1
        asl
        sta t32+2
        lda MATH_R2
        rol
        sta t32
        lda MATH_R3
        rol
        sta t32+1
        asl t32+2
        rol t32
        rol t32+1
        rts

; u16 = (u16, v16, w16) . the arrow at X (3 components, 2 apart) >> 14
dot14:  lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        ldy #0
@t:     lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda u16,y
        sta MATH_B_LO
        lda u16+1,y
        sta MATH_B_HI
        inx
        inx
        iny
        iny
        cpy #6
        bne @t
        jsr r_shr14_t
        rts
; t32+0..1 = RESULT >> 14 (keeps u16..w16 as they are)
r_shr14_t:
        lda MATH_R1
        asl
        sta t32+2
        lda MATH_R2
        rol
        sta t32
        lda MATH_R3
        rol
        sta t32+1
        asl t32+2
        rol t32
        rol t32+1
        rts
; the 16-bit number at X = -t32
neg_u_to:
        sec
        lda #0
        sbc t32
        sta 0,x
        lda #0
        sbc t32+1
        sta 1,x
        rts
; A = t32 (2.14) / 128, within -127..127
u_to_byte:
        lda t32
        asl
        lda t32+1
        rol
        cmp #$80
        bne :+
        lda #$81
:       rts

; ============================================================================
; Fill one face, clipped to the picture: one SPANS job
; (its corners: fpos in the face list; screen places in SX/SY)
; ============================================================================
fill_face:
        ldy fpos
        lda (fi_p),y
        sta fcnt
        ldx #0
@c:     iny
        lda (fi_p),y
        sta PV,x
        inx
        cpx fcnt
        bne @c
        lda PV
        sta PV,x                ; (the ring closed)
        ; its extent
        ldy PV
        lda SYL,y
        sta fy0
        sta fy1
        lda SYH,y
        sta fy0+1
        sta fy1+1
        lda SXL,y
        sta fx0
        sta fx1
        lda SXH,y
        sta fx0+1
        sta fx1+1
        ldx #1
@e:     cpx fcnt
        beq @ext
        ldy PV,x
        lda SYL,y               ; y < fy0?
        cmp fy0
        lda SYH,y
        sbc fy0+1
        bvc :+
        eor #$80
:       bpl :+
        lda SYL,y
        sta fy0
        lda SYH,y
        sta fy0+1
:       lda fy1                 ; fy1 < y?
        cmp SYL,y
        lda fy1+1
        sbc SYH,y
        bvc :+
        eor #$80
:       bpl :+
        lda SYL,y
        sta fy1
        lda SYH,y
        sta fy1+1
:       lda SXL,y               ; x < fx0?
        cmp fx0
        lda SXH,y
        sbc fx0+1
        bvc :+
        eor #$80
:       bpl :+
        lda SXL,y
        sta fx0
        lda SXH,y
        sta fx0+1
:       lda fx1                 ; fx1 < x?
        cmp SXL,y
        lda fx1+1
        sbc SXH,y
        bvc :+
        eor #$80
:       bpl :+
        lda SXL,y
        sta fx1
        lda SXH,y
        sta fx1+1
:       inx
        jmp @e
@nn:    rts
@ext:   ; nothing inside the picture: nothing to do
        lda fx1+1               ; right of it all < 0
        bmi @nn
        lda fx0+1               ; left > 319
        bmi :+
        cmp #1
        bcc :+
        bne @nn
        lda fx0
        cmp #64
        bcs @nn
:       lda fy1+1               ; bottom < 0
        bmi @nn
        lda fy0+1               ; top > 175
        bmi @t0
        bne @nn
        lda fy0
        cmp #VIEW_H
        bcs @nn
        sta rtop
        jmp @b
@t0:    lda #0
        sta rtop
@b:     lda fy1+1
        bne @b175
        lda fy1
        cmp #VIEW_H
        bcc :+
@b175:  lda #VIEW_H - 1
:       sta rbot
        ; a flat face (one row from top to bottom): nothing
        lda fy0
        cmp fy1
        bne :+
        lda fy0+1
        cmp fy1+1
        beq @nn
:       ; every edge into the tables: going down = the right edge, going up = the left
        ldx #0
@ed:    stx tmp2
        ldy PV,x                ; from a ...
        lda PV+1,x
        tax                     ; ... to b
        lda SYL,y
        cmp SYL,x
        bne :+
        lda SYH,y
        cmp SYH,x
        beq @nxe                ; flat: nothing
:       lda SYL,y               ; a above b (signed)?
        cmp SYL,x
        lda SYH,y
        sbc SYH,x
        bvc :+
        eor #$80
:       bmi @dn
        lda #0                  ; going up: the left edge, from b (top) to a
        sta eside
        stx etop
        sty ebot
        jmp @wk
@dn:    lda #1
        sta eside
        sty etop
        stx ebot
@wk:    jsr edge
@nxe:   ldx tmp2
        inx
        cpx fcnt
        bne @ed
        ; the job: rows rtop..rbot
        ldx xllp+1
        jsr spans_go
        lda tset                ; the other set of tables for the next face
        eor #1
        sta tset
        jmp set_tabs
@none:  rts

; a SPANS job: rows rtop..rbot, color fcol, the ends from the tables at page X
spans_go:
        ldy rtop
        clc
        lda YLO,y
        sta BLT_DST
        lda YHI,y
        adc bufhi
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        lda #0
        sta BLT_SRC
        sty BLT_SRC+1
        stx BLT_SRC+2
        sec
        lda rbot
        sbc rtop
        clc
        adc #1
        sta BLT_HEIGHT
        lda #0
        sta BLT_HEIGHT+1
        sta BLT_WIDTH+1
        sta BLT_DSTEP+1
        lda #1
        sta BLT_WIDTH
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
        rts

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

; ---- One edge, from corner etop down to corner ebot, into the left or right table:
; x on each row (fixed point 16.16, rounded) for the rows inside the picture only,
; each held within it (off the left: 0 / -1; off the right: 320 / 319: an empty row
; when a whole row is outside, as the blitter skips a row whose right < left)
edge:   ldx etop
        ldy ebot
        lda SXL,x
        sta xt
        lda SXH,x
        sta xt+1
        lda SYL,x
        sta yt
        lda SYH,x
        sta yt+1
        lda SXL,y
        sta xb
        lda SXH,y
        sta xb+1
        lda SYL,y
        sta yb
        lda SYH,y
        sta yb+1
        ; the rows: r0 = max(yt, 0), r1 = min(yb, 175); none inside: nothing
        lda yb+1
        bmi @none
        lda yt+1
        bmi @r0z
        bne @none
        lda yt
        cmp #VIEW_H
        bcs @none
        sta r0
        jmp @r1
@r0z:   lda #0
        sta r0
@r1:    lda yb+1
        bne @r1m
        lda yb
        cmp #VIEW_H
        bcc :+
@r1m:   lda #VIEW_H - 1
:       sta r1
        ; which table, and what off-picture means for it
        lda eside
        bne @right
        lda xllp
        sta tlp
        lda xllp+1
        sta tlp+1
        lda xlhp
        sta thp
        lda xlhp+1
        sta thp+1
        lda #0
        sta neglo
        sta neghi
        lda #<320
        sta ovlo
        lda #>320
        sta ovhi
        jmp @slope
@none:  rts
@right: lda xrlp
        sta tlp
        lda xrlp+1
        sta tlp+1
        lda xrhp
        sta thp
        lda xrhp+1
        sta thp+1
        lda #$FF
        sta neglo
        sta neghi
        lda #<319
        sta ovlo
        lda #>319
        sta ovhi
@slope: ; dy = yb - yt; dx = xb - xt: its size and its sign
        sec
        lda yb
        sbc yt
        sta edy
        lda yb+1
        sbc yt+1
        sta edy+1
        lda #0
        sta esign
        sec
        lda xb
        sbc xt
        sta adx
        lda xb+1
        sbc xt+1
        sta adx+1
        bpl :+
        inc esign
        ldx #adx
        jsr neg16
:       ; the step: |dx| / dy = whole . fraction (two divides)
        lda #MATH_DIV
        sta MATH_MODE
        lda adx
        sta MATH_A_LO
        lda adx+1
        sta MATH_A_HI
        lda #0
        sta MATH_AH_LO
        sta MATH_AH_HI
        lda edy
        sta MATH_B_LO
        lda edy+1
        sta MATH_B_HI           ; go
        lda MATH_R0
        sta step+2
        lda MATH_R1
        sta step+3
        lda MATH_R2             ; the remainder x 65536 / dy: the fraction
        sta MATH_AH_LO
        lda MATH_R3
        sta MATH_AH_HI
        lda #0
        sta MATH_A_LO
        sta MATH_A_HI
        lda edy+1
        sta MATH_B_HI           ; go (B_LO unchanged)
        lda MATH_R0
        sta step
        lda MATH_R1
        sta step+1
        ; the start: x at row r0 = xt + dx x (r0 - yt) / dy, + 1/2 (rounded)
        lda #0
        sta xfp
        lda #$80
        sta xfp+1
        lda xt
        sta xfp+2
        lda xt+1
        sta xfp+3
        sec
        lda r0
        sbc yt
        sta ek
        lda #0
        sbc yt+1
        sta ek+1
        ora ek
        bne :+
        jmp @signs
:
        lda #MATH_MUL
        sta MATH_MODE
        lda adx
        sta MATH_A_LO
        lda adx+1
        sta MATH_A_HI
        lda ek
        sta MATH_B_LO
        lda ek+1
        sta MATH_B_HI           ; go: |dx| x k
        lda MATH_R0
        sta t32
        lda MATH_R1
        sta t32+1
        lda MATH_R2
        sta t32+2
        lda MATH_R3
        sta t32+3
        lda #MATH_DIV
        sta MATH_MODE
        lda t32
        sta MATH_A_LO
        lda t32+1
        sta MATH_A_HI
        lda t32+2
        sta MATH_AH_LO
        lda t32+3
        sta MATH_AH_HI
        lda edy
        sta MATH_B_LO
        lda edy+1
        sta MATH_B_HI           ; go: / dy
        lda MATH_R0
        sta u16
        lda MATH_R1
        sta u16+1
        lda MATH_R2
        sta MATH_AH_LO
        lda MATH_R3
        sta MATH_AH_HI
        lda #0
        sta MATH_A_LO
        sta MATH_A_HI
        lda edy+1
        sta MATH_B_HI           ; go: the fraction
        lda esign
        bne @sub
        clc
        lda xfp
        adc MATH_R0
        sta xfp
        lda xfp+1
        adc MATH_R1
        sta xfp+1
        lda xfp+2
        adc u16
        sta xfp+2
        lda xfp+3
        adc u16+1
        sta xfp+3
        jmp @signs
@sub:   sec
        lda xfp
        sbc MATH_R0
        sta xfp
        lda xfp+1
        sbc MATH_R1
        sta xfp+1
        lda xfp+2
        sbc u16
        sta xfp+2
        lda xfp+3
        sbc u16+1
        sta xfp+3
@signs: lda esign               ; going left: the step is negative
        beq @go
        sec
        lda #0
        sbc step
        sta step
        lda #0
        sbc step+1
        sta step+1
        lda #0
        sbc step+2
        sta step+2
        lda #0
        sbc step+3
        sta step+3
@go:    lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldy r0
@row:   lda xfp+3               ; x (whole), held inside the picture
        bmi @neg
        bne @big
        lda xfp+2
        ldx #0
        jmp @st
@big:   cmp #1
        bne @ovr
        lda xfp+2
        cmp #64
        bcs @ovr
        ldx #1
        jmp @st
@neg:   lda neglo
        ldx neghi
        jmp @st
@ovr:   lda ovlo
        ldx ovhi
@st:    sta (tlp),y
        txa
        sta (thp),y
        clc
        lda xfp
        adc step
        sta xfp
        lda xfp+1
        adc step+1
        sta xfp+1
        lda xfp+2
        adc step+2
        sta xfp+2
        lda xfp+3
        adc step+3
        sta xfp+3
        cpy r1
        beq @done
        iny
        jmp @row
@done:  rts

; ============================================================================
; Lasers: yours (two beams to the crosshair), and a pirate's shot this frame
; ============================================================================
draw_lasers:
        lda lbeam
        beq @them
        lda frames
        and #1
        beq :+
        lda #PAL_FIRST + HUE_RED * 16 + 15
        bne :++
:       lda #PAL_FIRST + HUE_GOLD * 16 + 15
:       sta lcol
        lda #<40
        sta lx0
        lda #0
        sta lx0+1
        lda #VIEW_H - 1
        sta ly0
        lda #<157
        sta lx1
        lda #0
        sta lx1+1
        lda #89
        sta ly1
        jsr line
        lda #<280
        sta lx0
        lda #>280
        sta lx0+1
        lda #VIEW_H - 1
        sta ly0
        lda #<163
        sta lx1
        lda #0
        sta lx1+1
        lda #89
        sta ly1
        jsr line
@them:  ldx fire_on
        beq @r
        dex
        lda O_CON,x
        beq @r
        lda O_CXL,x
        sta lx0
        lda O_CXH,x
        sta lx0+1
        lda O_CY,x
        sta ly0
        jsr rnd
        and #63
        clc
        adc #128
        sta lx1
        lda #0
        sta lx1+1
        lda #VIEW_H - 1
        sta ly1
        lda #PAL_FIRST + HUE_GREEN * 16 + 15
        sta lcol
        jmp line
@r:     rts

; a line from (lx0, ly0) to (lx1, ly1) in color lcol: one LINE job (SPIN3DB's)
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
        sta BLT_ERR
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
        sta BLT_WIDTH+1
        jmp @go
@ym:    lda up
        beq @down
        jsr swap_ends
        jsr neg_ddx
@down:  ldx #1
        ldy #0
        lda ddx+1
        bpl @p
        jsr neg_ddx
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
        sta BLT_ERR
        lda ddx
        sta BLT_EMIN
        lda #0
        sta BLT_EMAJ+1
        sta BLT_ERR+1
        sta BLT_EMIN+1
        sta BLT_WIDTH+1
        ldx ady
        inx
        stx BLT_WIDTH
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
swap_ends:
        ldx lx0
        lda lx1
        sta lx0
        stx lx1
        ldx lx0+1
        lda lx1+1
        sta lx0+1
        stx lx1+1
        ldx ly0
        lda ly1
        sta ly0
        stx ly1
        rts
; BLT_DST = pixel (lx0, row Y) of the picture being drawn
blt_at: clc
        lda YLO,y
        adc lx0
        sta BLT_DST
        lda YHI,y
        adc lx0+1
        adc bufhi
        sta BLT_DST+1
        lda #0
        adc #0
        sta BLT_DST+2
        rts

; ============================================================================
; The game: shooting, damage, waves, the states
; ============================================================================
game_logic:
        lda hitflash
        beq :+
        dec hitflash
:       jsr msg_tick
        lda state
        cmp #S_PLAY
        beq @play
        cmp #S_DEAD
        beq @dead
        lda btn_new             ; the title: fire or start begins, quit leaves
        and #5
        beq :+
        jmp begin_game
:       lda btn_new
        and #8
        beq :+
        lda #1
        sta quit
:       rts
@dead:  lda stimer
        sec
        sbc dt
        bcs :+
        lda #0
:       sta stimer
        bne :+
        jmp title_start
:       rts
@play:  lda btn_new             ; quit: back to the title
        and #8
        beq :+
        jmp title_start
:       jsr hyper_logic
        lda state
        cmp #S_PLAY
        beq :+
        rts
:       ldx #lcool              ; the laser: cooling down
        jsr dec_dt
        ldx #lbeam
        jsr dec_dt
        ldx #ltemp
        jsr dec_dt
        lda overheat
        beq @hot
        lda ltemp
        cmp #120
        bcs @fire
        lda #0
        sta overheat
        jmp @fire
@hot:   lda ltemp
        cmp #230
        bcc @fire
        lda #1
        sta overheat
        lda #<t_hot
        ldx #>t_hot
        jsr message
@fire:  lda btn
        and #1
        beq @rech
        lda lcool
        ora overheat
        bne @rech
        jsr shoot
@rech:  lda frames              ; shields and energy come back slowly
        and #3
        bne :+
        lda shield
        cmp #255
        beq :+
        lda energy
        cmp #16
        bcc :+
        inc shield
:       lda frames
        and #7
        bne :+
        lda energy
        cmp #255
        beq :+
        inc energy
:       ; waves: all pirates gone -> a pause -> the next wave
        lda nlive
        bne @r
        lda stimer
        bne @count
        lda #150
        sta stimer
        lda wave
        beq @r
        lda #<t_clear
        ldx #>t_clear
        jmp message
@count: sec
        sbc dt
        bcs :+
        lda #0
:       sta stimer
        bne @r
        jmp wave_due
@r:     rts

msg_tick:
        lda msg_t
        beq @r
        sec
        sbc dt
        bcs :+
        lda #0
:       sta msg_t
        bne @r
        jmp clear_msg
@r:     rts

; the byte at zero page X -= dt, not below 0
dec_dt: lda 0,x
        sec
        sbc dt
        bcs :+
        lda #0
:       sta 0,x
        rts

; ---- Fire: the nearest pirate in the line of fire is hit ---------------------------
shoot:  lda #8
        sta lcool
        lda ltemp
        clc
        adc #14
        bcc :+
        lda #255
:       sta ltemp
        lda #5
        sta lbeam
        jsr sfx_laser
        lda #$FF
        sta tmp3                ; the one hit (none yet)
        lda #$FF
        sta w16
        lda #$7F
        sta w16+1               ; its depth
        ldx #0
@o:     stx obj
        lda O_TYPE,x
        cmp #T_PIRATE
        beq :+
        cmp #T_CARGO
        bne @n
:       jsr load_w
        jsr near16
        bcs @n
        lda wz+1                ; in front, nearer than 6000
        bmi @n
        cmp #>6000
        bcs @n
        ldx obj
        ldy O_SHAPE,x
        ldx #wx                 ; |x| < its size, |y| < its size
        jsr abs16
        cpx #0
        bne @n
        cmp SH_RAD_L,y
        bcs @n
        ldx #wy
        jsr abs16
        cpx #0
        bne @n
        cmp SH_RAD_L,y
        bcs @n
        lda wz                  ; nearer than the best so far?
        cmp w16
        lda wz+1
        sbc w16+1
        bcs @n
        lda wz
        sta w16
        lda wz+1
        sta w16+1
        lda obj
        sta tmp3
@n:     ldx obj
        inx
        cpx #MAXOBJ
        bne @o
        ldx tmp3
        bmi @r
        lda O_TYPE,x            ; a canister: just gone
        cmp #T_CARGO
        bne :+
        stx obj
        jsr load_w
        ldx obj
        jmp wreck
:       lda O_HP,x
        sec
        sbc #40
        sta O_HP,x
        beq :+
        bcs @ping
:       jmp destroy
@ping:  jmp sfx_ping
@r:     rts

; ---- A pirate (X) destroyed: debris, a bang, a kill -------------------------------
destroy:
        stx obj
        lda #0
        sta O_TYPE,x
        dec nlive
        sed
        clc
        lda kills
        adc #1
        sta kills
        lda kills+1
        adc #0
        sta kills+1
        cld
        jsr load_w
        jsr near16
        bcs :+
        lda wx
        sta pkx
        lda wx+1
        sta pkx+1
        lda wy
        sta pky
        lda wy+1
        sta pky+1
        lda wz
        sta pkz
        lda wz+1
        sta pkz+1
        jsr burst
:       jsr sfx_boom
        ldx obj
        jmp pirate_end

; ---- You are hit (A = how hard): the shield first, then the energy -----------------
damage: ldx state
        cpx #S_PLAY
        bne @r
        sta tmp
        lda #8
        sta hitflash
        jsr sfx_hit
        lda shield
        cmp tmp
        bcc @thru
        sbc tmp
        sta shield
@r:     rts
@thru:  lda tmp
        sec
        sbc shield
        sta tmp2
        lda #0
        sta shield
        lda energy
        sec
        sbc tmp2
        bcc @dead
        beq @dead
        sta energy
        rts
@dead:  lda #0
        sta energy
; ---- Your ship is lost ------------------------------------------------------------
die:    lda #S_DEAD
        sta state
        lda #200
        sta stimer
        lda #0
        sta lbeam
        sta thr
        sta thr+1
        sta pkx
        sta pkx+1
        sta pky+1
        sta pkz+1
        lda #<-20
        sta pky
        lda #$FF
        sta pky+1
        lda #80
        sta pkz
        jsr burst
        jsr burst
        jsr sfx_boom
        lda #<t_lost
        ldx #>t_lost
        jmp message

; ---- The next wave of pirates, ahead of you ---------------------------------------
spawn_wave:
        inc wave
        lda wave
        clc
        adc #1
        ldx cursys              ; (at most the system's security allows)
        ldy SYS_SEC,x
        cmp SEC_MAXWAVE,y
        bcc :+
        lda SEC_MAXWAVE,y
:       sta tmp3
        lda #0
        sta tmp4                ; (which one of the wave)
@s:     ldx #1                  ; a free place (0 is the station)
@f:     lda O_TYPE,x
        beq @got
        inx
        cpx #MAXOBJ
        bne @f
        jmp @done
@got:   stx obj
        lda #T_PIRATE
        sta O_TYPE,x
        lda #SH_JACKAL
        ldy #80
        lda wave
        cmp #3
        bcc @j
        lda tmp4
        and #1
        beq @j
        lda #SH_MANTA
        ldy #140
        bne :+
@j:     lda #SH_JACKAL
        ldy #80
:       sta O_SHAPE,x
        tya
        sta O_HP,x
        lda wave
        asl
        clc
        adc #16
        cmp #30
        bcc :+
        lda #30
:       sta O_SPD,x
        lda #0
        sta O_AI,x
        sta O_ROLL,x
        sta O_PITCH,x
        jsr rnd
        and #63
        adc #90
        sta O_FIRE,x
        jsr facing_us
        jsr rnd                 ; x: -2048..2047
        sta wx
        jsr rnd
        and #15
        sec
        sbc #8
        sta wx+1
        jsr sext_x
        jsr rnd                 ; y: -1024..1023
        sta wy
        jsr rnd
        and #7
        sec
        sbc #4
        sta wy+1
        jsr sext_y
        jsr rnd                 ; z: 3072..5119
        sta wz
        jsr rnd
        and #7
        clc
        adc #12
        sta wz+1
        lda #0
        sta wz+2
        jsr store_w
        inc nlive
        inc tmp4
        dec tmp3
        beq :+
        jmp @s
:
@done:  ; "WAVE n" (n: 1..99)
        lda wave
        ldx #0
:       cmp #10
        bcc :+
        sbc #10
        inx
        jmp :-
:       ora #'0'
        sta t_wave_n+1
        sta t_wave_d
        txa
        beq :+                  ; (one digit: "WAVE 7")
        ora #'0'
        sta t_wave_n
        lda #<t_wave
        ldx #>t_wave
        jmp message
:       lda #<t_wave1
        ldx #>t_wave1
        jmp message
sext_x: lda wx+1
        jsr sext
        sta wx+2
        rts
sext_y: lda wy+1
        jsr sext
        sta wy+2
        rts
sext:   and #$80
        beq :+
        lda #$FF
:       rts

; the arrows of something facing you: side -x, roof +y, nose -z
facing_us:
        lda #0
        ldx #17
:       sta wsx,x
        dex
        bpl :-
        lda #$C0
        sta wsx+1
        sta wnz+1
        lda #$40
        sta wry+1
        rts

; ---- Start a game ---------------------------------------------------------------
begin_game:
        jsr new_commander
        jsr enter_system
        lda #255
        sta shield
        sta energy
        lda #0
        sta ltemp
        sta lcool
        sta lbeam
        sta kills
        sta kills+1
        sta wave
        sta nlive
        sta newton
        sta overheat
        sta hitflash
        jsr music_stop
        lda #<t_start
        ldx #>t_start
        jmp message

; ---- The title -----------------------------------------------------------------
title_start:
        jsr clear_world
        lda #0
        sta obj
        tax
        lda #T_DEMO
        sta O_TYPE,x
        lda #SH_JACKAL
        sta O_SHAPE,x
        lda #0
        sta O_SPD,x
        jsr facing_us
        lda #0
        sta wx
        sta wx+1
        sta wx+2
        sta wy+1
        sta wy+2
        sta wz+2
        lda #8
        sta wy
        lda #<240
        sta wz
        lda #>240
        sta wz+1
        jsr store_w
        jsr set_light
        lda #S_TITLE
        sta state
        lda #0
        sta stimer
        sta msg_t
        sta lbeam
        jsr sfx_engine_off
        jsr music_start
        jmp title_screen

clear_world:
        lda #0
        ldx #MAXOBJ - 1
:       sta O_TYPE,x
        dex
        bpl :-
        ldx #NPART - 1
:       sta P_K,x
        dex
        bpl :-
        rts

set_light:                      ; from up, left, behind you (towards the light)
        lda #<-6062
        sta lightv
        lda #>-6062
        sta lightv+1
        lda #<9011
        sta lightv+2
        lda #>9011
        sta lightv+3
        lda #<-11469
        sta lightv+4
        lda #>-11469
        sta lightv+5
        rts

; ============================================================================
; The cockpit
; ============================================================================
cockpit_static:
        jsr clear_view_text
        lda #DASH               ; the panel
        ldx #30
        ldy #C_PANEL
        jsr clear_rows
        lda #DASH
        ldx #0
        jsr txt_at
        lda #C_LINE
        sta pcolor
        ldx #40
:       lda #CH_LINE
        jsr putc
        dex
        bne :-
        ldx #0                  ; the labels
@l:     lda lab_row,x
        beq @scan
        pha
        lda lab_col,x
        stx tmp4
        tax
        pla
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        ldx tmp4
        lda lab_txt_l,x
        ldy lab_txt_h,x
        tax
        tya
        jsr puts_xa
        ldx tmp4
        inx
        jmp @l
@scan:  lda #C_PANEL            ; the scanner's frame
        sta pcolor
        lda #0
        sta tmp3
        sta tmp4                ; (index into the map)
@sr:    lda tmp3
        clc
        adc #SC_ROW
        ldx #SC_COL
        jsr txt_at
        ldx #SC_W
@sc:    ldy tmp4
        lda SCANMAP,y
        jsr putc
        inc tmp4
        dex
        bne @sc
        inc tmp3
        lda tmp3
        cmp #SC_H
        bne @sr
        rts
lab_row:   .byte 23, 25, 27, 29, 23, 25, 27, 29, 0
lab_col:   .byte 1, 1, 1, 1, 28, 28, 28, 28
lab_txt_l: .byte <t_spd, <t_thr, <t_las, <t_mode, <t_shd, <t_nrg, <t_kil, <t_wav
lab_txt_h: .byte >t_spd, >t_thr, >t_las, >t_mode, >t_shd, >t_nrg, >t_kil, >t_wav

; every frame: the gauges, the counts, the scanner
cockpit:
        lda state
        cmp #S_DOCKING
        bcc :+
        rts
:       cmp #S_TITLE
        bne :+
        jmp hide_sprites
:       ; speed: |forward velocity| (32 = full): x 1.5 steps
        lda vel+5
        bpl :+
        eor #$FF
:       sta tmp
        lsr
        clc
        adc tmp
        ldx #5
        ldy #23
        jsr gauge_good
        lda newton              ; throttle (assisted only; yellow: backwards)
        beq :+
        lda #0
        beq @thg
:       lda thr+1
        bpl @thg0
        eor #$FF
        sta tmp
        asl
        asl                     ; (backwards: a quarter of the range, shown x 4)
        clc
        adc tmp
        sta tmp
        lda #C_WARN
        sta pcolor
        lda tmp
        ldx #5
        ldy #25
        jsr gauge
        jmp @thgd
@thg0:  sta tmp
        lsr
        clc
        adc tmp
@thg:   ldx #5
        ldy #25
        jsr gauge_good
@thgd:
        lda ltemp               ; the laser's heat
        jsr x3_16
        ldx #C_WARN
        ldy overheat
        beq :+
        ldx #C_BAD
:       stx pcolor
        ldx #5
        ldy #27
        jsr gauge
        lda shield
        jsr x3_16
        ldx #32
        ldy #23
        jsr gauge_lvl
        lda energy
        jsr x3_16
        ldx #32
        ldy #25
        jsr gauge_lvl
        lda #27                 ; kills
        ldx #34
        jsr txt_at
        lda #C_PANEL
        sta pcolor
        lda kills+1
        jsr put_bcd
        lda kills
        jsr put_bcd
        lda #29                 ; fuel (light years)
        ldx #33
        jsr txt_at
        lda fuel
        jsr put_tenths
        lda #29                 ; the flight mode
        ldx #6
        jsr txt_at
        lda #C_GOOD
        sta pcolor
        lda #<t_assist
        ldx #>t_assist
        ldy newton
        beq :+
        lda #C_WARN
        sta pcolor
        lda #<t_newton
        ldx #>t_newton
:       jsr puts_ax
        ; the cockpit's edge flashes red when we are hit
        lda #DASH
        ldx #0
        jsr txt_at
        lda #C_LINE
        ldy hitflash
        beq :+
        lda #C_BAD
:       sta pcolor
        ldx #40
:       lda #CH_LINE
        jsr putc
        dex
        bne :-
        jmp scanner

; A = 0..255 -> x 3 / 16 (0..47)
x3_16:  sta tmp
        lsr
        clc
        adc tmp                 ; (x 1.5, with the carry: 9 bits)
        ror                     ; x 0.75
        lsr
        lsr                     ; x 3 / 16
        rts
gauge_good:
        pha
        lda #C_GOOD
        sta pcolor
        pla
        jmp gauge
gauge_lvl:                      ; green, yellow below a third, red below a sixth
        pha
        lda #C_GOOD
        sta pcolor
        pla
        cmp #16
        bcs gauge
        pha
        lda #C_WARN
        sta pcolor
        pla
        cmp #8
        bcs gauge
        pha
        lda #C_BAD
        sta pcolor
        pla
; A = 0..48 steps, at row Y, column X: six characters of 8 steps
gauge:  sta tmp2
        tya
        jsr txt_at
        ldx #6
@c:     lda tmp2
        cmp #8
        bcc :+
        lda #8
:       sta tmp
        lda tmp2
        sec
        sbc tmp
        sta tmp2
        lda tmp
        clc
        adc #CH_BAR
        jsr putc
        dex
        bne @c
        rts

put_bcd:
        pha
        lsr
        lsr
        lsr
        lsr
        ora #'0'
        jsr putc
        pla
        and #15
        ora #'0'
        jmp putc
put_dec2:
        ldx #0
:       cmp #10
        bcc :+
        sbc #10
        inx
        jmp :-
:       pha
        txa
        ora #'0'
        jsr putc
        pla
        ora #'0'
        jmp putc

; ---- The scanner: a dot on a stalk for each object within 8192 units ---------------
; across = x, up the scanner = z (ahead), the stalk = y (up or down)
scanner:
        lda #<(VRAM_SPRITES + 8)
        ldx #>(VRAM_SPRITES + 8)
        ldy #STEP1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
@o:     stx obj
        lda O_TYPE,x
        beq @hide
        cmp #T_DEMO
        beq @hide
        ; the place / 256 (16 bits; only the low byte matters when it's in range)
        lda OBJW + (wx + 1 - W) * MAXOBJ,x ; x: wx+1, wx+2
        ldy OBJW + (wx + 2 - W) * MAXOBJ,x
        jsr in31
        bcs @hide
        sta u16
        lda OBJW + (wz + 1 - W) * MAXOBJ,x ; z
        ldy OBJW + (wz + 2 - W) * MAXOBJ,x
        jsr in31
        bcs @hide
        sta w16
        lda OBJW + (wy + 1 - W) * MAXOBJ,x ; y (up to +-63)
        ldy OBJW + (wy + 2 - W) * MAXOBJ,x
        jsr in63
        bcs @hide
        sta v16
        ; inside the circle? x^2 + z^2 < 31^2
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        lda u16
        jsr sq_term
        lda w16
        jsr sq_term
        lda MATH_R0
        cmp #<(31 * 31)
        lda MATH_R1
        sbc #>(31 * 31)
        bcs @hide
        jmp @show
@hide:  ldx #16                 ; both sprites off
        lda #0
:       sta VID_DATA
        dex
        bne :-
        jmp @next
@show:  ; px = SC_CX + x x 13 / 8; pz = SC_CY - z x 11 / 16; h = y / 2 (within +-15)
        lda u16
        ldy #13
        jsr smul_small
        ldx #3
        jsr sar16
        clc
        adc #<SC_CX
        sta lx0                 ; (px, 0..319)
        lda w16
        ldy #11
        jsr smul_small
        ldx #4
        jsr sar16
        sta tmp
        lda #SC_CY
        sec
        sbc tmp
        sta ly0                 ; (pz)
        lda v16
        cmp #$80
        ror
        bmi @hn
        cmp #16
        bcc @hok
        lda #15
        bne @hok
@hn:    cmp #$F1
        bcs @hok
        lda #$F1
@hok:   sta tmp3                ; h
        ldx obj
        ldy #3                  ; the color: pirates red, the station green, cargo gold
        lda O_TYPE,x
        cmp #T_STATION
        bne :+
        ldy #4
:       cmp #T_CARGO
        bne :+
        ldy #2 + HUE_GOLD
:       sty tmp4
        ; the stalk
        lda tmp3
        beq @nost
        bpl @sup
        eor #$FF
        clc
        adc #1
        tay                     ; |h|
        lda ly0                 ; below: from the plane down, the image upside down
        clc
        adc #1
        sta tmp2
        lda #SZ_FRONT | 2
        jmp @sput
@sup:   tay
        lda ly0
        sec
        sbc #15
        sta tmp2
        lda #SZ_FRONT
@sput:  sta tmp                 ; flags
        tya
        asl                     ; image k: 64 bytes each = 2 units of 32
        clc
        adc #<(SPRI_STALK0 >> 5)
        sta VID_DATA
        lda #(SPRI_STALK0 >> 13) & 15
        sta VID_DATA
        sec
        lda lx0
        sbc #1
        sta VID_DATA
        lda #0
        sbc #0
        sta VID_DATA
        lda tmp2
        sta VID_DATA
        lda #0
        sta VID_DATA
        lda tmp
        sta VID_DATA
        lda tmp4
        ora #SS_16 << 6
        sta VID_DATA
        jmp @dot
@nost:  ldx #8
        lda #0
:       sta VID_DATA
        dex
        bne :-
@dot:   lda #<(SPRI_DOT >> 5)
        sta VID_DATA
        lda #(SPRI_DOT >> 13) & 15
        sta VID_DATA
        sec
        lda lx0
        sbc #1
        sta VID_DATA
        lda #0
        sbc #0
        sta VID_DATA
        sec
        lda ly0
        sbc tmp3
        sec
        sbc #1
        sta VID_DATA
        lda #0
        sta VID_DATA
        lda #SZ_FRONT
        sta VID_DATA
        lda tmp4
        sta VID_DATA
@next:  ldx obj
        inx
        cpx #MAXOBJ
        beq :+
        jmp @o
:       ; the crosshair: sprite 0, while flying
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #STEP1 | ^VRAM_SPRITES
        jsr port0
        lda #<(SPRI_CROSS >> 5)
        sta VID_DATA
        lda #(SPRI_CROSS >> 13) & 15
        sta VID_DATA
        lda #160 - 7
        sta VID_DATA
        lda #0
        sta VID_DATA
        lda #88 - 7
        sta VID_DATA
        lda #0
        sta VID_DATA
        lda state
        cmp #S_PLAY
        bne :+
        lda #SZ_FRONT
:       sta VID_DATA            ; (dead: off)
        lda #(SS_16 << 6) | (SS_16 << 4) | (2 + HUE_GREEN)
        sta VID_DATA
        rts

; A (low), Y (high) = a coordinate / 256: within -31..31? A = it, C = 0 if so
in31:   cpy #0
        beq @p
        cpy #$FF
        bne @no
        cmp #$E1                ; -31..-1
        bcc @no
        clc
        rts
@p:     cmp #32
        bcs @no
        rts
@no:    sec
        rts
in63:   cpy #0
        beq @p
        cpy #$FF
        bne @no
        cmp #$C1
        bcc @no
        clc
        rts
@p:     cmp #64
        bcs @no
        rts
@no:    sec
        rts
; a term A x A (A signed)
sq_term:
        sta MATH_A_LO
        sta MATH_B_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        sta MATH_B_HI
        rts
; A:X = A (signed) x Y (small, positive)
smul_small:
        sta MATH_A_LO
        and #$80
        beq :+
        lda #$FF
:       sta MATH_A_HI
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        sty MATH_B_LO
        lda #0
        sta MATH_B_HI
        lda MATH_R0
        sta u16
        lda MATH_R1
        sta u16+1
        rts
; A = u16 >> X (arithmetic), the low byte
sar16:  lda u16+1
@s:     cmp #$80
        ror
        ror u16
        dex
        bne @s
        sta u16+1
        lda u16
        rts

hide_sprites:
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #STEP1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
        lda #0
:       sta VID_DATA
        sta VID_DATA
        inx
        bne :-
        rts

; ============================================================================
; Text on the screen (40 columns: cell = row x 256 + column x 2: character, colors)
; ============================================================================
txt_at: sta VID_ADDR_M
        txa
        asl
        sta VID_ADDR_L
        lda #STEP1
        sta VID_ADDR_H
        rts
putc:   sta VID_DATA
        lda pcolor
        sta VID_DATA
        rts
; the string at A (low), X (high)
puts_ax:
        sta ptr
        stx ptr+1
        jmp puts
puts_xa:
        stx ptr
        sta ptr+1
puts:   ldy #0
@l:     lda (ptr),y
        beq @r
        sta VID_DATA
        lda pcolor
        sta VID_DATA
        iny
        bne @l
@r:     rts
; spaces on rows A..X-1, colors Y
clear_rows:
        sta tmp
        stx tmp2
        sty tmp3
@r:     lda tmp
        ldx #0
        jsr txt_at
        ldx #40
@c:     lda #' '
        sta VID_DATA
        lda tmp3
        sta VID_DATA
        dex
        bne @c
        inc tmp
        lda tmp
        cmp tmp2
        bne @r
        rts
clear_view_text:
        lda #0
        ldx #DASH
        ldy #$01
        jmp clear_rows

; a message over the view, for a few seconds
message:
        sta mtext
        stx mtext+1
        lda #150
        sta msg_t
        jsr clear_msg
        lda mtext
        sta ptr
        lda mtext+1
        sta ptr+1
        ldy #0                  ; its length -> the column to center it
:       lda (ptr),y
        beq :+
        iny
        bne :-
:       tya
        lsr
        sta tmp
        lda #20
        sec
        sbc tmp
        tax
        lda #3
        jsr txt_at
        lda #C_MSG
        sta pcolor
        jmp puts
clear_msg:
        lda #3
        ldx #4
        ldy #$01
        jmp clear_rows

title_screen:
        jsr clear_view_text
        lda #DASH
        ldx #30
        ldy #C_PANEL
        jsr clear_rows
        ldx #0
@l:     lda tt_row,x
        beq @r
        stx tmp4
        pha
        lda tt_col,x
        tax
        pla
        jsr txt_at
        ldx tmp4
        lda tt_color,x
        sta pcolor
        lda tt_txt_l,x
        ldy tt_txt_h,x
        tax
        tya
        jsr puts_xa
        ldx tmp4
        inx
        jmp @l
@r:     rts
tt_row:   .byte 2, 4, 19, 23, 24, 25, 26, 27, 28, 29, 0
tt_col:   .byte 12, 8, 10, 2, 2, 2, 2, 2, 2, 2
tt_color: .byte C_TITLE, C_SUB, $0F, C_LABEL, C_LABEL, C_LABEL, C_LABEL, C_LABEL, C_LABEL, C_LABEL
tt_txt_l: .byte <t_title, <t_sub, <t_press, <t_h1, <t_h2, <t_h3, <t_h4, <t_h5, <t_h7, <t_h6
tt_txt_h: .byte >t_title, >t_sub, >t_press, >t_h1, >t_h2, >t_h3, >t_h4, >t_h5, >t_h7, >t_h6

; ============================================================================
; Sound: the SID. Voice 1 the laser, voice 2 bangs and hits, voice 3 the engine
; ============================================================================
laser_t = $870E
bang_t  = $870F
sound_setup:
        lda #15
        sta SID_MODE_VOL
        lda #$00
        sta SID_PW_LO
        lda #$08
        sta SID_PW_HI
        lda #$09
        sta SID_AD
        lda #$00
        sta SID_SR
        lda #$40
        sta SID_CTRL
        lda #$80
        sta SID_CTRL+7
        lda #$10
        sta SID_CTRL+14
        lda #$00
        sta SID_AD+14
        lda #$50
        sta SID_SR+14
        lda #0
        sta laser_t
        sta bang_t
        sta mus_on
        rts
sfx_laser:
        lda #$00
        sta SID_FREQ_LO
        lda #$60
        sta SID_FREQ_HI
        lda #$40
        sta SID_CTRL
        lda #$41
        sta SID_CTRL
        lda #7
        sta laser_t
        rts
sfx_boom:
        lda #$06
        ldx #$0C
        jmp noise
sfx_hit:
        lda #$28
        ldx #$09
        jmp noise
sfx_ping:
        lda #$60
        ldx #$06
noise:  sta SID_FREQ_HI+7
        stx SID_AD+7
        lda #0
        sta SID_SR+7
        lda #$80
        sta SID_CTRL+7
        lda #$81
        sta SID_CTRL+7
        lda #2
        sta bang_t
        rts
sfx_engine_on:
        lda #$11
        sta SID_CTRL+14
        rts
sfx_engine_off:
        lda #$10
        sta SID_CTRL+14
        rts
sound_frame:
        lda mus_on              ; (the title: the music has all three voices)
        beq :+
        jmp music_frame
:       lda laser_t             ; the laser's note falls, then stops
        beq @b
        dec laser_t
        bne :+
        lda #$40
        sta SID_CTRL
        jmp @b
:       lda laser_t
        asl
        asl
        asl
        adc #$08
        sta SID_FREQ_HI
@b:     lda bang_t              ; a bang: the gate off after a moment (it rings out)
        beq @e
        dec bang_t
        bne @e
        lda #$80
        sta SID_CTRL+7
@e:     lda vel+5               ; the engine: higher with speed
        bpl :+
        eor #$FF
:       lsr
        clc
        adc #3
        sta SID_FREQ_HI+14
        rts

; ---- The title theme: three voices stepping through their notes ------------------
; (a voice: note, length in sixteenths; note 0 a rest; 255: from the top again)
mus_on   = $8710
mus_tick = $8711
mus_left = $8712                ; (3) sixteenths left of each voice's note
mus_pl   = $8715                ; (3) where each voice is in its list
mus_ph   = $8718
music_start:
        ldx #2
@v:     lda #0
        sta mus_left,x
        lda mus_lo,x
        sta mus_pl,x
        lda mus_hi,x
        sta mus_ph,x
        ldy voff,x
        lda MUS_AD,x
        sta SID_AD,y
        lda MUS_SR,x
        sta SID_SR,y
        lda MUS_PWL,x
        sta SID_PW_LO,y
        lda MUS_PWH,x
        sta SID_PW_HI,y
        lda MUS_WAVE,x
        sta SID_CTRL,y
        dex
        bpl @v
        lda #TICK
        sta mus_tick
        lda #1
        sta mus_on
        rts
music_stop:
        lda #0
        sta mus_on
        sta SID_CTRL
        sta SID_CTRL+7
        sta SID_CTRL+14
        jmp sound_setup
music_frame:
        lda mus_tick
        sec
        sbc dt
        sta mus_tick
        beq :+
        bcs @r
:       clc                     ; a sixteenth has passed
        adc #TICK
        sta mus_tick
        ldx #2
@v:     lda mus_left,x
        bne @hold
        jsr mus_next
@hold:  dec mus_left,x
        dex
        bpl @v
@r:     rts
; voice X: its next note
mus_next:
        lda mus_pl,x
        sta ptr2
        lda mus_ph,x
        sta ptr2+1
        ldy #0
        lda (ptr2),y
        cmp #255
        bne :+
        lda mus_lo,x            ; the end: from the top
        sta ptr2
        sta mus_pl,x
        lda mus_hi,x
        sta ptr2+1
        sta mus_ph,x
        lda (ptr2),y
:       sta tmp                 ; the note
        iny
        lda (ptr2),y
        sta mus_left,x          ; its length
        clc
        lda mus_pl,x
        adc #2
        sta mus_pl,x
        bcc :+
        inc mus_ph,x
:       ldy voff,x
        lda MUS_WAVE,x          ; the gate off (a rest; or before a new note)
        sta SID_CTRL,y
        lda tmp
        beq @r
        stx tmp2
        tax
        lda FREQ_L,x
        sta SID_FREQ_LO,y
        lda FREQ_H,x
        sta SID_FREQ_HI,y
        ldx tmp2
        lda MUS_WAVE,x
        ora #1
        sta SID_CTRL,y          ; the gate on: the note starts
@r:     rts
voff:   .byte 0, 7, 14
mus_lo: .byte <MUS_V0, <MUS_V1, <MUS_V2
mus_hi: .byte >MUS_V0, >MUS_V1, >MUS_V2

; ============================================================================
; Setting up, and putting things back
; ============================================================================
video_setup:
        lda #VM_40COL
        sta VID_MODE
        lda #0
        sta VID_SCROLL
        sta VID_CURSOR
        sta VID_BACKDROP
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_HSCROLL+1
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        lda #0                  ; every text cell: a space (rows 0..31)
        ldx #32
        ldy #$01
        jsr clear_rows
        jsr hide_sprites
        lda #3                  ; sprites on, 320 x 240
        sta VID_SPRITES
        ; the sprite images
        lda #<SPR_VRAM
        ldx #>SPR_VRAM
        ldy #STEP1 | ^SPR_VRAM
        jsr port0
        lda #<SPRDATA
        sta ptr
        lda #>SPRDATA
        sta ptr+1
        lda #<SPRBYTES
        ldx #>SPRBYTES
        jsr copy_out
        ; our characters
        lda #<(VRAM_FONT + CH_FIRST * 16)
        ldx #>(VRAM_FONT + CH_FIRST * 16)
        ldy #STEP1 | ^VRAM_FONT
        jsr port0
        lda #<GLYPHS
        sta ptr
        lda #>GLYPHS
        sta ptr+1
        lda #<(NGLYPHS * 16)
        ldx #>(NGLYPHS * 16)
        jsr copy_out
        ; the color ramps, and the cockpit's colors
        lda #PAL_FIRST * 2
        clc
        jsr pal_point
        ldx #0
:       lda PALDATA,x
        sta VID_DATA
        inx
        bne :-
        ldx #0
:       lda PALDATA + 256,x
        sta VID_DATA
        inx
        cpx #<(PALBYTES - 256)
        bne :-
        ldx #0
@cp:    lda COCKPIT_PAL,x
        cmp #255
        beq @lay
        asl
        clc
        jsr pal_point
        lda COCKPIT_PAL+1,x
        sta VID_DATA
        lda COCKPIT_PAL+2,x
        sta VID_DATA
        inx
        inx
        inx
        jmp @cp
@lay:   ; both pictures black, then layer 0 shows them
        lda #0
        sta back
        jsr set_back
        jsr clear_view
        lda #1
        sta back
        jsr set_back
        jsr clear_view
        jsr blt_wait
        lda #<(BUF0 >> 9)
        sta VID_L0+LR_TILEBASE
        lda #LM_BITMAP | LD_8BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        rts

; copy A:X bytes from (ptr) to the port
copy_out:
        sta tmp
        stx tmp2
        ldy #0
@c:     lda tmp
        ora tmp2
        beq @r
        lda (ptr),y
        sta VID_DATA
        iny
        bne :+
        inc ptr+1
:       lda tmp
        bne :+
        dec tmp2
:       dec tmp
        jmp @c
@r:     rts

; port 0 at the video address A (low), X (middle), Y (step | bit 16)
port0:  sta VID_ADDR_L
        stx VID_ADDR_M
        sty VID_ADDR_H
        rts

pal_point:                      ; port 0 to palette byte A (+ 256 if C)
        sta VID_ADDR_L
        lda #>(VRAM_PALETTE & $FFFF)
        adc #0
        sta VID_ADDR_M
        lda #STEP1 | ^VRAM_PALETTE
        sta VID_ADDR_H
        rts

save_state:
        lda #0
        clc
        jsr pal_point
        ldx #0
:       lda VID_DATA
        sta pal_save,x
        inx
        bne :-
:       lda VID_DATA
        sta pal_save+256,x
        inx
        bne :-
        lda #<(VRAM_FONT + 192 * 16)
        ldx #>(VRAM_FONT + 192 * 16)
        ldy #STEP1 | ^VRAM_FONT
        jsr port0
        ldx #0
:       lda VID_DATA
        sta font_save,x
        lda VID_DATA
        sta font_save+256,x
        lda VID_DATA
        sta font_save+512,x
        lda VID_DATA
        sta font_save+768,x
        inx
        bne :-
        rts

restore_state:
        lda #0
        clc
        jsr pal_point
        ldx #0
:       lda pal_save,x
        sta VID_DATA
        inx
        bne :-
:       lda pal_save+256,x
        sta VID_DATA
        inx
        bne :-
        lda #<(VRAM_FONT + 192 * 16)
        ldx #>(VRAM_FONT + 192 * 16)
        ldy #STEP1 | ^VRAM_FONT
        jsr port0
        ldx #0
:       lda font_save,x
        sta VID_DATA
        lda font_save+256,x
        sta VID_DATA
        lda font_save+512,x
        sta VID_DATA
        lda font_save+768,x
        sta VID_DATA
        inx
        bne :-
        rts

; ---- Random numbers: a 16-bit Galois shift register, 8 steps a byte ----------------
rnd:    tya
        pha
        ldy #8
        lda rng
:       asl
        rol rng+1
        bcc :+
        eor #$39
:       dey
        bne :--
        sta rng
        pla
        tay
        lda rng
        rts

; ============================================================================
; Text
; ============================================================================
t_title:  .byte "S T A R L A N E", 0
t_sub:    .byte "MILESTONE 3: THE GALAXY", 0
t_press:  .byte "PRESS FIRE OR ENTER", 0
t_h1:     .byte "LEFT STICK / ARROWS    PITCH, ROLL", 0
t_h2:     .byte "RIGHT STICK / W S      THROTTLE", 0
t_h3:     .byte "RIGHT STICK / A D      YAW", 0
t_h4:     .byte "R1 / CROSS / SPACE     FIRE", 0
t_h5:     .byte "TRIANGLE / N           FLIGHT ASSIST", 0
t_h6:     .byte "SELECT / ESC           QUIT", 0
t_h7:     .byte "L1 / H                 HYPERSPACE JUMP", 0
t_spd:    .byte "SPD", 0
t_thr:    .byte "THR", 0
t_las:    .byte "LAS", 0
t_mode:   .byte "FLY", 0
t_shd:    .byte "SHD", 0
t_nrg:    .byte "NRG", 0
t_kil:    .byte "KILLS", 0
t_wav:    .byte "FUEL", 0
t_assist: .byte "ASSIST", 0
t_newton: .byte "NEWTON", 0
t_assist_on:  .byte "FLIGHT ASSIST ON", 0
t_assist_off: .byte "FLIGHT ASSIST OFF: NEWTONIAN", 0
t_hot:    .byte "LASER OVERHEATED", 0
t_clear:  .byte "WAVE CLEARED", 0
t_lost:   .byte "YOUR SHIP IS LOST", 0
t_start:  .byte "PIRATES REPORTED NEAR THE STATION", 0
t_wave:   .byte "WAVE "
t_wave_n: .byte "00: PIRATES INBOUND", 0
t_wave1:  .byte "WAVE "
t_wave_d: .byte "0: PIRATES INBOUND", 0

; ============================================================================
; Data (sw/tools/make_starlane_data.py)
; ============================================================================
.include "starlane/station.s"
.include "starlane/galaxy.s"
.include "starlane_data.inc"

; the program must end below its RAM tables (VXL: the first one)
.assert * <= VXL, error, "STARLANE: the program runs into its RAM tables at $7800"

; ============================================================================
; Mirage 64 — MIRAGE PATROL, a side-scrolling shooter (sw/games/patrol.s)
; ============================================================================
; An original game for the Mirage 64, and the milestone of Phase 10: it uses
; everything the machine gained there.
;
;     RUN "GAMES/PATROL"
;     START: play (and pause)   D-pad: fly   CROSS or SQUARE: fire
;     SELECT (on the title screen): back to BASIC
;     (In the lab bench: F9 makes the keyboard pad 1: arrows, Z, Enter, right Shift)
;
;   - LAYER 0: the landscape of HILLS (tiles made by the program from sine
;     waves), scrolling in three bands at three speeds: RASTER INTERRUPTS split it
;   - LAYER 1: the text, 40 columns, transparent: the score line and messages
;   - SPRITES: the ship (32x16), its shots, three kinds of enemies, their shots,
;     explosions; 27 sprites, written to the chip every picture
;   - VSYNC INTERRUPT: the beat of the game (60 per second), the music and the
;     sound effects (SOUND CHIP: bass, arpeggio, effects on voice 3)
;   - the GAMEPADS at $D700: either pad plays
;
; It takes over the whole machine: it loads at $1000 (where BASIC's programs
; live) and leaves through BASIC's cold start, like SIDPLAY.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Pixel art: "0".."F" a pixel's color (sprite palette, offset 4), "." = 0 ---
.macro PIX s
    .repeat .strlen(s) / 2, i
        .scope
            ch = .strat(s, i * 2)
            cl = .strat(s, i * 2 + 1)
            vh = ((ch >= '0') && (ch <= '9')) * (ch - '0') + ((ch >= 'A') && (ch <= 'F')) * (ch - 'A' + 10)
            vl = ((cl >= '0') && (cl <= '9')) * (cl - '0') + ((cl >= 'A') && (cl <= 'F')) * (cl - 'A' + 10)
            .byte vh << 4 | vl
        .endscope
    .endrep
.endmacro

; ---- Video memory --------------------------------------------------------------
MAP      = $4000                ; layer 0's map ($04000), 64 x 32 tiles
TILES    = $8000                ; its tiles ($08000)
VIMG     = $12000               ; the sprites' images
.define IMG(lbl) ((VIMG + (lbl - img_ship)) >> 5)     ; -> attributes +0 (low byte), +1 (bits 3..0)
.define IMGLO(lbl) .lobyte(IMG(lbl))
.define IMGHI(lbl) ((VIMG >> 13) & 15)              ; (all images in one 8 KB window: see the .assert)
SKY      = 32                   ; the sky's shades: palette entries 32..41
SPAL     = 4                    ; the sprites' palette offset (entries 64..79); 5 = all white (a hit)

; ---- Sprites ---------------------------------------------------------------------
NB   = 6                        ; the ship's shots:      sprites 1..6
NE   = 12                       ; enemies:               sprites 7..18
NEB  = 8                        ; the enemies' shots:    sprites 19..26
SPR_B  = 1
SPR_E  = 7
SPR_EB = 19
NSPR   = 27

; ---- Zero page (BASIC's: free, BASIC isn't running) -------------------------------
state     = $10                 ; 0 title, 1 playing, 2 game over, 3 paused
frame_go  = $11                 ; the VSYNC interrupt sets it: a new picture
fcount    = $12
pad       = $13                 ; both pads' buttons, 1 = pressed (pad 1 OR pad 2)
padh      = $14
padold    = $15
padhold   = $16
px_lo     = $17                 ; the ship: X (0..288), Y (16..224)
px_hi     = $18
py        = $19
lives     = $1A
pstate    = $1B                 ; 0 flying, 1 exploding, 2 gone (waiting)
ptimer    = $1C
invuln    = $1D                 ; frames of blinking (can't be hit)
cool      = $1E                 ; frames until the next shot
hud_dirty = $1F
score     = $20                 ; (3) BCD, lowest byte first
hiscore   = $23                 ; (3)
spawn_t   = $26
wave      = $27
level     = $28
tmp       = $2A
tmp2      = $2B
tmp3      = $2C
tmp4      = $2D
ptr       = $2E                 ; (2)
over_t    = $30
mus_step  = $31                 ; music (in the interrupt)
mus_t     = $32
sfx_t     = $33                 ; sound effect on voice 3 (in the interrupt)
sfx_lo    = $34
sfx_hi    = $35
sfx_dlo   = $36
sfx_dhi   = $37
event     = $38                 ; the next raster event
pos       = $39                 ; (9) the three bands' scroll (fraction, pixel lo, pixel hi)
old_cinv  = $42                 ; (2)
old_speed = $44
; (the landscape generator's, from HILLS)
col       = $45
row       = $46
band      = $47
rows      = $48
first     = $49
ytop      = $4A
uni       = $4B
xlo       = $4C
xhi       = $4D
yy        = $4E
first_v   = $4F
next_tile = $50                 ; (2)
hbuf      = $52                 ; (8)
s_bx      = $5A                 ; collision boxes: a, b (x1 x2 y1 y2, X halved)
s_ax1     = $5B
s_ax2     = $5C
s_ay1     = $5D
s_ay2     = $5E
sfx_wave  = $5F                 ; the effect's waveform
seed      = $61                 ; (2) the random generator
padnew    = tmp4                ; buttons pressed since the last picture

; ---- RAM tables ($0400-$0FFF: free) --------------------------------------------------
tbuf      = $0400               ; (32) a tile being made
b_on      = $0420               ; the ship's shots
b_xl      = b_on + NB
b_xh      = b_xl + NB
b_y       = b_xh + NB
e_on      = $0440               ; enemies: 0 none, 1 flying, 2 exploding
e_type    = e_on + NE           ; 0 wisp, 1 dart, 2 pod
e_xl      = e_type + NE
e_xh      = e_xl + NE
e_y       = e_xh + NE
e_base    = e_y + NE
e_ph      = e_base + NE
e_hp      = e_ph + NE
e_t       = e_hp + NE           ; pod: frames to its next shot; exploding: frames so far
e_flash   = e_t + NE
eb_on     = $04C0               ; the enemies' shots
eb_xl     = eb_on + NEB
eb_xh     = eb_xl + NEB
eb_y      = eb_xh + NEB
eb_dy     = eb_y + NEB
attr      = $0500               ; (NSPR x 8) the sprites' attributes, written to $1F800 every picture
pal_save  = $0600               ; (512) the whole palette as it was

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  sei
        cld
        lda CINV                ; (the kernel's handler: we chain to it, and restore it)
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        cli
        lda SPEED
        sta old_speed
        lda #3                  ; 25 MHz (the raster splits need it)
        sta SPEED
        jsr save_palette
        jsr set_palette
        jsr landscape           ; the tiles and the map (HILLS's generator)
        jsr upload_images
        jsr text_setup
        jsr sound_setup
        lda #$5A
        sta seed
        lda #$C3
        sta seed+1
        lda #0
        sta hiscore
        sta hiscore+1
        sta hiscore+2
        sta score
        sta score+1
        sta score+2
        lda #3
        sta lives
        jsr layers_on
        jsr irq_on
        jmp title

; ============================================================================
; The game's states
; ============================================================================
title:  lda #0
        sta state
        jsr clear_objects
        jsr clear_text
        jsr hud
        ldx #<t_title1
        ldy #>t_title1
        lda #9
        jsr print_center
        ldx #<t_title2
        ldy #>t_title2
        lda #12
        jsr print_center
        ldx #<t_title3
        ldy #>t_title3
        lda #14
        jsr print_center
        ldx #<t_title4
        ldy #>t_title4
        lda #16
        jsr print_center
        lda #40                 ; the ship parades across the title screen
        sta px_lo
        lda #0
        sta px_hi
        sta pstate
        sta invuln
        lda #160
        sta py
@loop:  jsr wait_frame
        jsr read_pads
        lda fcount              ; the ship bobs up and down
        lsr
        lsr
        and #63
        tax
        lda sine,x
        jsr sar2
        jsr sar2
        clc
        adc #160
        sta py
        jsr sprites_out
        lda padnew
        and #PAD_START
        bne play
        lda padnew
        and #PAD_SELECT
        beq @loop
        jmp leave

; ---- Playing ------------------------------------------------------------------------
play:   jsr clear_text
        jsr clear_objects
        lda #0
        sta score
        sta score+1
        sta score+2
        sta wave
        sta level
        lda #3
        sta lives
        lda #90
        sta spawn_t
        jsr new_ship
        lda #1
        sta state
        sta hud_dirty
@loop:  jsr wait_frame
        jsr read_pads
        lda padnew              ; START: pause
        and #PAD_START
        beq @go
        jsr pause
@go:    jsr ship
        jsr shots
        jsr spawn
        jsr enemies
        jsr enemy_shots
        jsr hits
        jsr sprites_out
        lda hud_dirty
        beq @nohud
        jsr hud
@nohud: lda state
        cmp #2
        bne @loop
        ; ---- Game over --------------------------------------------------------------
        ldx #<t_over
        ldy #>t_over
        lda #12
        jsr print_center
        lda #180
        sta over_t
@over:  jsr wait_frame
        jsr read_pads
        jsr shots               ; (the world goes on a little)
        jsr enemies
        jsr enemy_shots
        jsr sprites_out
        dec over_t
        bne @over
        jmp title

pause:  ldx #<t_paused
        ldy #>t_paused
        lda #12
        jsr print_center
        lda #3
        sta state
@p:     jsr wait_frame
        jsr read_pads
        lda padnew
        and #PAD_START
        beq @p
        lda #1
        sta state
        lda #12
        jmp clear_row

; ---- Back to BASIC -------------------------------------------------------------------
leave:  sei
        lda #0
        sta VID_IEN
        lda #$FF
        sta VID_ISR
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        cli
        lda #0
        sta VID_SPRITES
        sta VID_L0+LR_CONFIG
        sta VID_BACKDROP
        sta VID_MODE            ; 80 columns again
        sta VID_SCROLL
        ldx #$18                ; the sound chip: silent
@sid:   sta SID,x
        dex
        bpl @sid
        jsr restore_palette
        lda #SCR_COLOR_DEFAULT
        sta SCR_COLOR
        jsr color_all
        lda #VC_ON | VC_BLINK
        sta VID_CURSOR
        lda old_speed
        sta SPEED
        lda #FF                 ; clear the screen
        jsr K_CHROUT
        jmp BASIC_COLD          ; (we overwrote BASIC's program area: start fresh)

; ============================================================================
; One picture's work
; ============================================================================
wait_frame:
@w:     lda frame_go            ; set by the VSYNC interrupt
        beq @w
        lda #0
        sta frame_go
        inc fcount
        rts

; Both pads together; padnew = buttons pressed since the last picture
PAD_SELECT = %00000001
PAD_START  = %00001000
PAD_UP     = %00010000
PAD_RIGHT  = %00100000
PAD_DOWN   = %01000000
PAD_LEFT   = %10000000
PADH_FIRE  = %11000000          ; CROSS or SQUARE
read_pads:
        lda pad
        sta padold
        lda PAD1
        ora PAD2
        sta pad
        lda PAD1H
        ora PAD2H
        sta padh
        lda padold
        eor #$FF
        and pad
        sta padnew
        rts

; ---- The ship ----------------------------------------------------------------------------
new_ship:
        lda #24
        sta px_lo
        lda #0
        sta px_hi
        sta pstate
        lda #112
        sta py
        lda #120
        sta invuln
        rts

ship:   lda invuln
        beq @vuln
        dec invuln
@vuln:  lda pstate
        beq @fly
        cmp #1
        bne @gone
        inc ptimer              ; exploding: 4 frames of 6 pictures each
        lda ptimer
        cmp #24
        bcc @r
        lda #2
        sta pstate
        lda #60
        sta ptimer
@r:     rts
@gone:  dec ptimer              ; gone: wait a second, then the next ship (or the end)
        bne @r
        lda lives
        bne @next
        lda #2
        sta state               ; game over
        rts
@next:  jmp new_ship
@fly:   lda pad
        and #PAD_UP
        beq @nu
        lda py
        cmp #18
        bcc @nu
        dec py
        dec py
@nu:    lda pad
        and #PAD_DOWN
        beq @nd
        lda py
        cmp #222
        bcs @nd
        inc py
        inc py
@nd:    lda pad
        and #PAD_LEFT
        beq @nl
        lda px_hi
        bne @left
        lda px_lo
        cmp #4
        bcc @nl
@left:  lda px_lo
        sec
        sbc #2
        sta px_lo
        bcs @nl
        dec px_hi
@nl:    lda pad
        and #PAD_RIGHT
        beq @nr
        lda px_hi
        beq @right
        lda px_lo
        cmp #<(288 - 2)
        bcs @nr
@right: lda px_lo
        clc
        adc #2
        sta px_lo
        bcc @nr
        inc px_hi
@nr:    lda cool
        beq @fire
        dec cool
        rts
@fire:  lda padh                ; fire: a free shot slot
        and #PADH_FIRE
        beq @nf
        ldx #NB - 1
@slot:  lda b_on,x
        beq @found
        dex
        bpl @slot
@nf:    rts
@found: lda #1
        sta b_on,x
        lda px_lo
        clc
        adc #20
        sta b_xl,x
        lda px_hi
        adc #0
        sta b_xh,x
        lda py
        clc
        adc #4
        sta b_y,x
        lda #8
        sta cool
        jmp sfx_shot

; ---- The ship's shots: 6 pixels a picture to the right ---------------------------------
shots:  ldx #NB - 1
@b:     lda b_on,x
        beq @next
        lda b_xl,x
        clc
        adc #6
        sta b_xl,x
        bcc @chk
        inc b_xh,x
@chk:   lda b_xh,x              ; off the right edge (320)?
        beq @next
        lda b_xl,x
        cmp #<320
        bcc @next
        lda #0
        sta b_on,x
@next:  dex
        bpl @b
        rts

; ---- New enemies -----------------------------------------------------------------------
; Every so often a group: 5 wisps in a wave, 3 darts, or a pod. Faster with each level.
spawn:  dec spawn_t
        beq @go
        rts
@go:    inc wave
        lda wave
        and #7
        bne @lvl
        lda level
        cmp #8
        bcs @lvl
        inc level               ; every 8 groups: harder
@lvl:   lda level
        asl
        asl
        asl
        sta tmp
        lda #130
        sec
        sbc tmp
        sta spawn_t             ; 130, 122, ... 66 pictures between groups
        jsr random
        and #3
        beq @darts
        cmp #3
        bne @wisps
        jmp @pod
@wisps: ; 5 wisps: one height, one after the other
        jsr random
        and #127
        clc
        adc #48
        sta tmp2                ; their middle line
        lda #0
        sta tmp3                ; (n)
@w:     jsr free_enemy
        bmi @done
        lda #0
        sta e_type,x
        lda tmp3                ; X = 330 + n x 24
        asl
        asl
        asl
        sta tmp
        asl
        adc tmp
        clc
        adc #<330
        sta e_xl,x
        lda #>330
        adc #0
        sta e_xh,x
        lda tmp2
        sta e_base,x
        sta e_y,x
        lda tmp3                ; phases one after the other: a snake
        asl
        asl
        asl
        asl
        asl
        sta e_ph,x
        lda #1
        sta e_hp,x
        inc tmp3
        lda tmp3
        cmp #5
        bne @w
@done:  rts
@darts: lda #0
        sta tmp3
@d:     jsr free_enemy
        bmi @done
        lda #1
        sta e_type,x
        lda tmp3                ; X = 330 + n x 32, at three heights
        asl
        asl
        asl
        asl
        asl
        clc
        adc #<330
        sta e_xl,x
        lda #>330
        adc #0
        sta e_xh,x
        jsr random
        and #127
        clc
        adc #40
        sta e_y,x
        lda #1
        sta e_hp,x
        inc tmp3
        lda tmp3
        cmp #3
        bne @d
        rts
@pod:   jsr free_enemy
        bmi @done
        lda #2
        sta e_type,x
        lda #<330
        sta e_xl,x
        lda #>330
        sta e_xh,x
        jsr random
        and #127
        clc
        adc #40
        sta e_y,x
        lda #3
        sta e_hp,x
        lda #40
        sta e_t,x
        rts

; X = a free enemy slot (N = 0), or N = 1: none free. It is set to "flying".
free_enemy:
        ldx #NE - 1
@f:     lda e_on,x
        beq @got
        dex
        bpl @f
        rts                     ; (X = $FF: N = 1)
@got:   lda #1
        sta e_on,x
        lda #0
        sta e_flash,x
        sta e_t,x
        rts

; ---- The enemies move (and the pods shoot) -------------------------------------------
enemies:
        ldx #NE - 1
@e:     lda e_on,x
        bne @on
@next:  dex
        bpl @e
        rts
@on:    cmp #2
        bne @fly
        inc e_t,x               ; exploding: 4 frames of 4 pictures
        lda e_t,x
        cmp #16
        bcc @next
        lda #0
        sta e_on,x
        beq @next
@fly:   lda e_flash,x
        beq @nf
        dec e_flash,x
@nf:    lda e_type,x
        beq @wisp
        cmp #1
        beq @dart
        ; pod: 1 pixel a picture; shoots at the ship
        lda #1
        jsr e_left
        dec e_t,x
        bne @out
        lda level
        asl
        asl
        sta tmp
        lda #70
        sec
        sbc tmp
        sta e_t,x
        jsr enemy_fire
        jmp @out
@wisp:  lda #2                  ; wisp: 2 pixels a picture, a sine wave up and down
        jsr e_left
        lda e_ph,x
        clc
        adc #4
        sta e_ph,x
        tay
        lda sine,y
        jsr sar2
        clc
        adc e_base,x
        sta e_y,x
        jmp @out
@dart:  lda #4                  ; dart: fast, and it steers toward the ship
        jsr e_left
        lda fcount
        and #1
        bne @out
        lda e_y,x
        cmp py
        beq @out
        bcs @up
        inc e_y,x
        bne @out
@up:    dec e_y,x
@out:   lda e_xh,x              ; gone past the left edge (X < -16)?
        bpl @keep
        lda e_xl,x
        cmp #<-16
        bcs @keep
        lda #0
        sta e_on,x
@keep:  jmp @next

e_left: sta tmp                 ; enemy X -= A
        lda e_xl,x
        sec
        sbc tmp
        sta e_xl,x
        bcs @r
        dec e_xh,x
@r:     rts

; A shot from enemy X toward the ship (straight, slightly up or down)
enemy_fire:
        txa
        pha
        ldy #NEB - 1
@s:     lda eb_on,y
        beq @got
        dey
        bpl @s
        pla
        tax
        rts
@got:   lda #1
        sta eb_on,y
        lda e_xl,x
        sta eb_xl,y
        lda e_xh,x
        sta eb_xh,y
        lda e_y,x
        clc
        adc #4
        sta eb_y,y
        lda #0                  ; up, straight or down toward the ship
        sta eb_dy,y
        lda e_y,x
        sec
        sbc py
        bcc @down
        cmp #16
        bcc @done
        lda #$FF
        bne @set
@down:  cmp #<-16
        bcs @done
        lda #1
@set:   sta eb_dy,y
@done:  pla
        tax
        rts

; ---- The enemies' shots: 3 pixels a picture to the left ------------------------------------
enemy_shots:
        ldx #NEB - 1
@s:     lda eb_on,x
        beq @next
        lda eb_xl,x
        sec
        sbc #3
        sta eb_xl,x
        bcs @y
        dec eb_xh,x
@y:     lda eb_y,x
        clc
        adc eb_dy,x
        sta eb_y,x
        cmp #8
        bcc @off
        cmp #236
        bcs @off
        lda eb_xh,x
        bpl @next
@off:   lda #0
        sta eb_on,x
@next:  dex
        bpl @s
        rts

; ============================================================================
; Hits: boxes overlap? (X halved, so all fit in a byte; Y in pixels)
; ============================================================================
hits:   ; the ship's shots against the enemies
        ldx #NB - 1
@b:     lda b_on,x
        beq @nb
        lda b_xh,x              ; shot box: 16 x 4 (X halved: 8)
        lsr
        lda b_xl,x
        ror
        sta s_bx
        ldy #NE - 1
@e:     lda e_on,y
        cmp #1
        bne @ne
        lda e_xh,y              ; only enemies on the screen (0 <= X < 320)
        bmi @ne
        lsr
        lda e_xl,y
        ror
        cmp #160
        bcs @ne
        ; overlap in X: shot [bx, bx+8) and enemy [ex+1, ex+7)
        sta tmp
        clc
        adc #7
        cmp s_bx
        bcc @ne
        beq @ne
        lda s_bx
        clc
        adc #8
        sec
        sbc #1
        cmp tmp
        bcc @ne
        ; in Y: shot [by+2, by+6) and enemy [ey+2, ey+14)
        lda b_y,x
        clc
        adc #6
        sta tmp
        lda e_y,y
        clc
        adc #2
        cmp tmp
        bcs @ne
        lda e_y,y
        clc
        adc #14
        sta tmp
        lda b_y,x
        clc
        adc #2
        cmp tmp
        bcs @ne
        ; a hit
        lda #0
        sta b_on,x
        jsr enemy_hit
        jmp @nb
@ne:    dey
        bpl @e
@nb:    dex
        bpl @b

        ; the ship against enemies and their shots
        lda pstate
        bne @r
        lda invuln
        bne @r
        lda px_hi               ; ship box: X halved [px/2+2, px/2+14), Y [py+4, py+12)
        lsr
        lda px_lo
        ror
        clc
        adc #2
        sta s_ax1
        clc
        adc #12
        sta s_ax2
        lda py
        clc
        adc #4
        sta s_ay1
        adc #8
        sta s_ay2
        ldy #NE - 1
@pe:    lda e_on,y
        cmp #1
        bne @pne
        lda e_xh,y
        bmi @pne
        lsr
        lda e_xl,y
        ror
        cmp #160
        bcs @pne
        sta tmp                 ; enemy [ex/2+1, ex/2+7), [ey+2, ey+14)
        inc tmp
        clc
        adc #7
        sta tmp2
        lda e_y,y
        clc
        adc #2
        sta tmp3
        adc #12
        jsr overlap
        bcs @dead
@pne:   dey
        bpl @pe
        ldy #NEB - 1
@ps:    lda eb_on,y
        beq @pns
        lda eb_xh,y
        bmi @pns
        lsr
        lda eb_xl,y
        ror
        sta tmp                 ; shot [x/2+1, x/2+3), [y+2, y+6)
        inc tmp
        clc
        adc #3
        sta tmp2
        lda eb_y,y
        clc
        adc #2
        sta tmp3
        adc #4
        jsr overlap
        bcs @dead
@pns:   dey
        bpl @ps
@r:     rts
@dead:  lda #1                  ; the ship explodes
        sta pstate
        lda #0
        sta ptimer
        dec lives
        lda #1
        sta hud_dirty
        jmp sfx_death

; Box b = [tmp, tmp2) x [tmp3, A) against the ship's box: C = 1 if they overlap
overlap:
        cmp s_ay1               ; b.y2 > a.y1
        bcc @no
        beq @no
        lda tmp3                ; b.y1 < a.y2
        cmp s_ay2
        bcs @no
        lda tmp2                ; b.x2 > a.x1
        cmp s_ax1
        bcc @no
        beq @no
        lda tmp                 ; b.x1 < a.x2
        cmp s_ax2
        bcs @no
        sec
        rts
@no:    clc
        rts

; Enemy Y is hit: flash white; out of hits: explode, score
enemy_hit:
        txa                     ; (X: the caller's loop)
        pha
        jsr @hit
        pla
        tax
        rts
@hit:   lda #6
        sta e_flash,y
        lda e_hp,y
        sec
        sbc #1
        sta e_hp,y
        bne @r
        lda #2
        sta e_on,y
        lda #0
        sta e_t,y
        lda e_type,y            ; 100, 150 or 300 points
        tay
        lda points,y
        jsr add_score
        jmp sfx_boom
@r:     rts

points: .byte $01, $02, $05     ; (hundreds, BCD)

add_score:                      ; score += A hundreds (BCD)
        sed
        clc
        adc score+1
        sta score+1
        lda score+2
        adc #0
        sta score+2
        cld
        lda score+2             ; a new high score?
        cmp hiscore+2
        bcc @hud
        bne @hi
        lda score+1
        cmp hiscore+1
        bcc @hud
@hi:    lda score
        sta hiscore
        lda score+1
        sta hiscore+1
        lda score+2
        sta hiscore+2
@hud:   lda #1
        sta hud_dirty
        rts

; ============================================================================
; The sprites: all 27, as they are now, into the chip (port 0 -> $1F800)
; ============================================================================
sprites_out:
        ; sprite 0: the ship (blinking while it can't be hit; exploding; gone)
        ldx #0
        lda pstate
        beq @ship
        cmp #1
        bne @noship
        lda ptimer              ; the explosion's frames, at the ship's middle
        lsr
        lsr
        lsr
        tay
        lda exp_img,y
        sta attr+0
        lda #IMGHI(img_exp0)
        sta attr+1
        lda px_lo
        clc
        adc #8
        sta attr+2
        lda px_hi
        adc #0
        sta attr+3
        lda #(SS_16 << 6) | (SS_16 << 4) | SPAL
        sta attr+7
        jmp @shipxy
@ship:  lda invuln
        and #4
        bne @noship
        lda fcount              ; the engine's flame flickers
        and #2
        beq @f1
        lda #IMGLO(img_ship2)
        bne @f2
@f1:    lda #IMGLO(img_ship)
@f2:    sta attr+0
        lda #IMGHI(img_ship)
        sta attr+1
        lda px_lo
        sta attr+2
        lda px_hi
        sta attr+3
        lda #(SS_16 << 6) | (SS_32 << 4) | SPAL
        sta attr+7
@shipxy:
        lda py
        sta attr+4
        lda #0
        sta attr+5
        lda #SZ_FRONT | $10
        sta attr+6
        jmp @shots
@noship:
        lda #0
        sta attr+6

@shots: ldx #0                  ; sprites 1..6: the shots (16 x 8)
@b:     txa
        asl
        asl
        asl
        tay                     ; Y = (sprite 1 + X) x 8 - 8 ... (attr offset = 8 + X x 8)
        lda b_on,x
        beq @boff
        lda #IMGLO(img_bullet)
        sta attr+8+0,y
        lda #IMGHI(img_bullet)
        sta attr+8+1,y
        lda b_xl,x
        sta attr+8+2,y
        lda b_xh,x
        and #3
        sta attr+8+3,y
        lda b_y,x
        sta attr+8+4,y
        lda #0
        sta attr+8+5,y
        lda #SZ_FRONT
        sta attr+8+6,y
        lda #(SS_8 << 6) | (SS_16 << 4) | SPAL
        sta attr+8+7,y
        bne @bn
@boff:  lda #0
        sta attr+8+6,y
@bn:    inx
        cpx #NB
        bne @b

        ldx #0                  ; sprites 7..18: the enemies (16 x 16)
@e:     txa
        asl
        asl
        asl
        tay
        lda e_on,x
        bne @eon
        sta attr+SPR_E*8+6,y
        jmp @en
@eon:   cmp #2
        beq @boom
        lda e_type,x            ; its picture: 2 frames, every 8 pictures
        asl
        sta tmp
        lda fcount
        lsr
        lsr
        lsr
        and #1
        ora tmp
        sta tmp
        stx tmp2
        tax
        lda e_img,x
        ldx tmp2
        jmp @eimg
@boom:  lda e_t,x               ; exploding: 4 frames
        lsr
        lsr
        stx tmp2
        tax
        lda exp_img,x
        ldx tmp2
@eimg:  sta attr+SPR_E*8+0,y
        lda #IMGHI(img_wisp)
        sta attr+SPR_E*8+1,y
        lda e_xl,x
        sta attr+SPR_E*8+2,y
        lda e_xh,x
        and #3
        sta attr+SPR_E*8+3,y
        lda e_y,x
        sta attr+SPR_E*8+4,y
        lda #0
        sta attr+SPR_E*8+5,y
        lda #SZ_FRONT
        sta attr+SPR_E*8+6,y
        lda e_flash,x           ; a hit: all white for a moment (palette offset 5)
        beq @epal
        lda #(SS_16 << 6) | (SS_16 << 4) | (SPAL + 1)
        bne @esz
@epal:  lda #(SS_16 << 6) | (SS_16 << 4) | SPAL
@esz:   sta attr+SPR_E*8+7,y
@en:    inx
        cpx #NE
        bne @e

        ldx #0                  ; sprites 19..26: the enemies' shots (8 x 8)
@s:     txa
        asl
        asl
        asl
        tay
        lda eb_on,x
        bne @son
        sta attr+SPR_EB*8+6,y
        beq @sn
@son:   lda #IMGLO(img_ebullet)
        sta attr+SPR_EB*8+0,y
        lda #IMGHI(img_ebullet)
        sta attr+SPR_EB*8+1,y
        lda eb_xl,x
        sta attr+SPR_EB*8+2,y
        lda eb_xh,x
        and #3
        sta attr+SPR_EB*8+3,y
        lda eb_y,x
        sta attr+SPR_EB*8+4,y
        lda #0
        sta attr+SPR_EB*8+5,y
        lda #SZ_FRONT
        sta attr+SPR_EB*8+6,y
        lda #SPAL
        sta attr+SPR_EB*8+7,y
@sn:    inx
        cpx #NEB
        bne @s

        ; ... and all of them into the chip
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #VID_INCR_1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
@out:   lda attr,x
        sta VID_DATA
        inx
        cpx #NSPR * 8
        bne @out
        rts

e_img:  .byte IMGLO(img_wisp), IMGLO(img_wisp2), IMGLO(img_dart), IMGLO(img_dart2)
        .byte IMGLO(img_pod), IMGLO(img_pod2)
exp_img: .byte IMGLO(img_exp0), IMGLO(img_exp1), IMGLO(img_exp2), IMGLO(img_exp3)

; ============================================================================
; Text: 40 columns, white on transparent
; ============================================================================
hud:    lda #0
        sta hud_dirty
        ldx #<t_score
        ldy #>t_score
        lda #0
        sta tmp
        jsr print_at            ; (row 0, column 0)
        lda #6
        ldx #score
        jsr print_bcd
        ldx #<t_hi
        ldy #>t_hi
        lda #15
        sta tmp
        lda #0
        jsr print_at
        lda #18
        ldx #hiscore
        jsr print_bcd
        ldx #<t_ships
        ldy #>t_ships
        lda #30
        sta tmp
        lda #0
        jsr print_at
        lda lives
        ora #'0'
        sta tmp
        lda #0
        ldx #37
        jsr text_pos
        lda tmp
        sta VID_DATA
        rts

; Print the 0-terminated string at Y:X at row A, column tmp
print_at:
        stx ptr
        sty ptr+1
        ldx tmp
        jsr text_pos
        ldy #0
@c:     lda (ptr),y
        beq @r
        sta VID_DATA
        lda #$01
        sta VID_DATA
        iny
        bne @c
@r:     rts

; Print it centered on row A
print_center:
        stx ptr
        sty ptr+1
        pha
        ldy #0
@len:   lda (ptr),y
        beq @got
        iny
        bne @len
@got:   tya
        lsr
        sta tmp
        lda #20
        sec
        sbc tmp
        sta tmp
        pla
        ldx ptr
        ldy ptr+1
        jmp print_at

; 6 BCD digits of the 3 bytes at zero page X, at row 0, column A
print_bcd:
        stx ptr
        ldy #0
        sty ptr+1
        tax
        lda #0
        jsr text_pos_xa
        ldy #2
@d:     lda (ptr),y
        lsr
        lsr
        lsr
        lsr
        jsr @digit
        lda (ptr),y
        and #15
        jsr @digit
        dey
        bpl @d
        rts
@digit: ora #'0'
        sta VID_DATA
        lda #$01
        sta VID_DATA
        rts

; Port 0 to text row A, column X (characters: step 1, char then colors)
text_pos:
text_pos_xa:
        sta tmp3                ; the row: the middle byte of the address (row x 256)
        txa
        asl                     ; the column x 2 (character, colors): the low byte
        ldx tmp3
        ldy #VID_INCR_1
        jmp port0

clear_row:                      ; row A: spaces
        ldx #0
        jsr text_pos
        ldx #40
@c:     lda #' '
        sta VID_DATA
        lda #$01
        sta VID_DATA
        dex
        bne @c
        rts

clear_text:                     ; every row of the 128 x 32 map: spaces, white on transparent
        lda #0
        ldx #0
        ldy #VID_INCR_1
        jsr port0
        ldx #32
        ldy #0
@c:     lda #' '
        sta VID_DATA
        lda #$01
        sta VID_DATA
        iny
        cpy #128
        bne @c
        ldy #0
        dex
        bne @c
        rts

color_all:                      ; every cell's colors = SCR_COLOR (leaving)
        lda #1
        ldx #0
        ldy #VID_INCR_2
        jsr port0
        ldx #16
        ldy #0
        lda SCR_COLOR
@c:     sta VID_DATA
        iny
        bne @c
        dex
        bne @c
        rts

text_setup:
        lda #VM_40COL           ; 40 columns: big letters on the 320x240 world
        sta VID_MODE
        lda #0
        sta VID_SCROLL
        sta VID_CURSOR          ; no cursor
        jmp clear_text

port0:  sta VID_ADDR_L
        stx VID_ADDR_M
        sty VID_ADDR_H
        rts

clear_objects:
        lda #0
        ldx #NB - 1
@b:     sta b_on,x
        dex
        bpl @b
        ldx #NE - 1
@e:     sta e_on,x
        dex
        bpl @e
        ldx #NEB - 1
@s:     sta eb_on,x
        dex
        bpl @s
        rts

; A random byte: a 16-bit LFSR (shift register with feedback), 8 steps at a time.
; (A simpler "x 5 + 17" repeated its low bits in step with the spawn timer: every
; group came out the same kind.)
random: ldy #8
        lda seed
@step:  asl
        rol seed+1
        bcc @n
        eor #$39                ; the feedback taps (a 16-bit polynomial)
@n:     dey
        bne @step
        sta seed
        rts

sar2:   jsr sar1                ; signed divide by 4 / by 2
sar1:   cmp #$80
        ror
        rts

; ============================================================================
; Setting up
; ============================================================================
layers_on:
        lda #1                  ; layer 0: tiles, 4 bits, 320x240, map 64 x 32
        sta VID_L0+LR_MAPSIZE
        lda #>MAP / 2
        sta VID_L0+LR_MAPBASE
        lda #>TILES / 2
        sta VID_L0+LR_TILEBASE
        lda #0
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_HSCROLL+1
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        ldx #8
@p:     sta pos,x
        dex
        bpl @p
        lda #SKY
        sta VID_BACKDROP
        lda #LM_TILES | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        lda #3                  ; sprites on, 320x240
        sta VID_SPRITES
        rts

upload_images:
        lda #<VIMG
        ldx #>VIMG
        ldy #VID_INCR_1 | ^VIMG
        jsr port0
        lda #<img_ship
        sta ptr
        lda #>img_ship
        sta ptr+1
        ldy #0
@i:     lda (ptr),y
        sta VID_DATA
        inc ptr
        bne @n
        inc ptr+1
@n:     lda ptr
        cmp #<img_end
        bne @i
        lda ptr+1
        cmp #>img_end
        bne @i
        rts

save_palette:                   ; the whole palette (512 bytes) -> pal_save
        lda #0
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

set_palette:                    ; the landscape's colors, the sky, the sprites'
        lda #$22
        jsr pal_point
        ldx #0
@l:     lda land_colors,x
        sta VID_DATA
        inx
        cpx #12
        bne @l
        lda #$40
        jsr pal_point
        ldx #0
@s:     lda sky,x
        sta VID_DATA
        inx
        cpx #20
        bne @s
        lda #$80                ; entries 64..95: the sprites, and all white
        jsr pal_point
        ldx #0
@p:     lda sprite_colors,x
        sta VID_DATA
        inx
        cpx #64
        bne @p
        rts

pal_point:                      ; port 0 to palette byte A of the first 256 ($1F000 + A)
        ldx #>(VRAM_PALETTE & $FFFF)
        ldy #VID_INCR_1 | ^VRAM_PALETTE
        jmp port0

sound_setup:
        ldx #$18
        lda #0
@c:     sta SID,x
        dex
        bpl @c
        lda #$08                ; bass (voice 1): sawtooth, short
        sta SID+5
        lda #$84
        sta SID+6
        lda #$06                ; arpeggio (voice 2): pulse, short
        sta SID+12
        lda #$42
        sta SID+13
        lda #$00
        sta SID+9
        lda #$06
        sta SID+10              ; pulse width $600
        lda #$0F                ; volume 15
        sta SID+24
        lda #1
        sta mus_t
        lda #0
        sta mus_step
        sta sfx_t
        rts

; ============================================================================
; The interrupts: raster splits (the bands), VSYNC (the beat, the music)
; ============================================================================
irq_on: sei
        lda #<game_irq
        sta CINV
        lda #>game_irq
        sta CINV+1
        jsr first_event
        lda #VI_RASTER | VI_VSYNC
        sta VID_ISR
        sta VID_IEN
        cli
        rts

game_irq:
        lda VID_ISR
        and #VI_RASTER
        beq @vsync
        sta VID_ISR
        jsr next_event
@vsync: lda VID_ISR
        and #VI_VSYNC
        beq @done
        sta VID_ISR
        lda #1
        sta frame_go
        lda state               ; (paused: the world stands still, but not the music)
        cmp #3
        beq @still
        jsr move_bands
@still: jsr first_event
        jsr music
        jsr sfx
@done:  jmp (old_cinv)

NEV = 10
next_event:
        ldx event
        cpx #NEV
        bcs @none
        lda ev_color,x
        sta VID_BACKDROP
        lda ev_band,x
        jsr set_scroll
        inc event
        ldx event
        cpx #NEV
        bcs @none
        lda ev_line,x
        sta VID_RASTER
        lda ev_hi,x
        sta VID_RASTER_HI
@none:  rts

move_bands:
        ldx #0
@b:     lda pos,x
        clc
        adc speed_frac,x
        sta pos,x
        lda pos+1,x
        adc speed_px,x
        sta pos+1,x
        lda pos+2,x
        adc #0
        and #1
        sta pos+2,x
        inx
        inx
        inx
        cpx #9
        bne @b
        rts

first_event:
        lda #SKY
        sta VID_BACKDROP
        lda #0
        sta event
        jsr set_scroll
        lda ev_line
        sta VID_RASTER
        lda ev_hi
        sta VID_RASTER_HI
        rts

irq_tmp = $60                   ; (the interrupt's own temporary)
set_scroll:
        sta irq_tmp
        asl
        adc irq_tmp
        tay
        lda pos+1,y
        sta VID_L0+LR_HSCROLL
        lda pos+2,y
        sta VID_L0+LR_HSCROLL+1
        rts

; The music: 64 steps of 7 pictures; bass on voice 1, an arpeggio on voice 2
music:  dec mus_t
        bne @gate
        lda #7
        sta mus_t
        ldx mus_step
        lda mus_bass,x
        cmp #255
        beq @lead
        tay
        lda note_lo,y
        sta SID+0
        lda note_hi,y
        sta SID+1
        lda #$21                ; sawtooth + GATE
        sta SID+4
@lead:  lda mus_lead,x
        tay
        lda note_lo,y
        sta SID+7
        lda note_hi,y
        sta SID+8
        lda #$41                ; pulse + GATE
        sta SID+11
        inx
        txa
        and #63
        sta mus_step
        rts
@gate:  lda mus_t               ; let go of both notes before the next step
        cmp #2
        bne @r
        lda #$20
        sta SID+4
        lda #$40
        sta SID+11
@r:     rts

; Sound effects on voice 3: a frequency that slides, for sfx_t pictures
sfx_shot:
        lda #$00
        ldx #$30
        ldy #$41                ; pulse
        jsr sfx_start
        lda #<-$0500
        sta sfx_dlo
        lda #>-$0500
        sta sfx_dhi
        lda #6
        sta sfx_t
        lda #$08                ; attack 0, decay 8
        sta SID+19
        rts
sfx_boom:
        lda #$00
        ldx #$0C
        ldy #$81                ; noise
        jsr sfx_start
        lda #<-$0020
        sta sfx_dlo
        lda #>-$0020
        sta sfx_dhi
        lda #4
        sta sfx_t
        lda #$0A
        sta SID+19
        rts
sfx_death:
        lda #$00
        ldx #$20
        ldy #$81
        jsr sfx_start
        lda #<-$0060
        sta sfx_dlo
        lda #>-$0060
        sta sfx_dhi
        lda #30
        sta sfx_t
        lda #$0C
        sta SID+19
        rts
sfx_start:                      ; A/X = start frequency, Y = waveform (+ GATE)
        sta sfx_lo
        stx sfx_hi
        lda #0
        sta SID+20              ; sustain 0, release 0
        sty sfx_wave
        rts

sfx:    lda sfx_t
        beq @r
        dec sfx_t
        beq @off
        lda sfx_lo
        sta SID+14
        clc
        adc sfx_dlo
        sta sfx_lo
        lda sfx_hi
        sta SID+15
        adc sfx_dhi
        sta sfx_hi
        lda sfx_wave
        ora #1
        sta SID+18
@r:     rts
@off:   lda sfx_wave
        and #$FE
        sta SID+18
        rts

; ============================================================================
; The landscape: HILLS's generator (see sw/examples/hills.s)
; ============================================================================
landscape:
        lda #<MAP
        ldx #>MAP
        ldy #VID_INCR_1
        jsr port0
        ldx #16
        ldy #0
        tya
@clr:   sta VID_DATA
        iny
        bne @clr
        dex
        bne @clr
        lda #<TILES
        ldx #>TILES
        ldy #VID_INCR_1
        jsr port0
        ldx #0
@solid: lda solid_of,x
        ldy #32
@sol2:  sta VID_DATA
        dey
        bne @sol2
        inx
        cpx #4
        bne @solid
        ldx #0
@cloud: lda cloud,x
        jsr expand
        inx
        inx
        cpx #16
        bne @cloud
        ldx #1
@cloud2:
        lda cloud,x
        jsr expand
        inx
        inx
        cpx #17
        bne @cloud2
        lda #6
        sta next_tile
        lda #0
        sta next_tile+1
        sta first
        sta band
@cl:    ldx band
        lda clouds,x
        sta row
        lda clouds+1,x
        sta col
        lda #4
        jsr put_map
        inc col
        lda #5
        jsr put_map
        inc band
        inc band
        lda band
        cmp #clouds_end - clouds
        bne @cl
        lda #0
        ldx #9
        ldy #10
        jsr make_band
        lda #1
        ldx #19
        ldy #11
        jmp make_band

make_band:
        sta band
        stx first
        sty rows
        lda #0
        sta col
@col:   ldx #0
@h:     txa
        sta tmp
        lda col
        asl
        asl
        asl
        ora tmp
        sta xlo
        lda col
        lsr
        lsr
        lsr
        lsr
        lsr
        sta xhi
        jsr height
        sta hbuf,x
        inx
        cpx #8
        bne @h
        lda #0
        sta row
@row:   lda row
        asl
        asl
        asl
        sta ytop
        jsr make_tile
        jsr put_map_ax
        inc row
        lda row
        cmp rows
        bne @row
        inc col
        lda col
        cmp #64
        bne @col
        rts

height: lda band
        bne @hills
        lda xhi
        lsr
        lda xlo
        ror
        tay
        lda sine,y
        jsr sar2
        clc
        adc #36
        sta tmp
        lda xlo
        asl
        sta yy
        lda xhi
        rol
        sta first_v
        lda yy
        clc
        adc xlo
        sta yy
        lda first_v
        adc xhi
        lsr
        lda yy
        ror
        tay
        lda sine,y
        jsr sar2
        jsr sar1
        jmp @sum
@hills: lda xlo
        clc
        adc #96
        tay
        lda sine,y
        jsr sar2
        jsr sar1
        clc
        adc #22
        sta tmp
        lda xlo
        asl
        clc
        adc #30
        tay
        lda sine,y
        jsr sar2
        jsr sar2
@sum:   clc
        adc tmp
        bpl @ok
        lda #0
@ok:    rts

make_tile:
        lda #$FF
        sta uni
        ldy #0
@py:    tya
        lsr
        lsr
        clc
        adc ytop
        sta yy
        ldx #0
@px:    lda hbuf,x
        jsr color
        asl
        asl
        asl
        asl
        sta tmp
        lda hbuf+1,x
        jsr color
        ora tmp
        sta tbuf,y
        iny
        inx
        inx
        cpx #8
        bne @px
        cpy #32
        bne @py
        lda uni
        bmi @new
        beq @zero
        cmp #5
        bcs @new
        sec
        sbc #1
@zero:  ldx #0
        rts
@new:   lda next_tile
        sta xlo
        lda next_tile+1
        sta xhi
        ldx #5
@x32:   asl xlo
        rol xhi
        dex
        bne @x32
        lda xlo
        clc
        adc #<TILES
        pha
        lda xhi
        adc #>TILES
        tax
        pla
        ldy #VID_INCR_1
        jsr port0
        ldx #0
@w:     lda tbuf,x
        sta VID_DATA
        inx
        cpx #32
        bne @w
        lda next_tile
        ldx next_tile+1
        inc next_tile
        bne @done
        inc next_tile+1
@done:  rts

color:  sta first_v
        lda yy
        cmp first_v
        bcc @above
        sec
        sbc first_v
        cmp #3
        bcs @below
        lda band
        bne @grass
        lda #5
        bne @got
@grass: lda #6
        bne @got
@below: lda band
        beq @rock
        lda yy
        cmp #72
        bcc @hill
        lda #4
        bne @got
@hill:  lda #3
        bne @got
@rock:  lda #2
        bne @got
@above: lda band
        beq @c0
        lda #2
        bne @got
@c0:    lda #0
@got:   sta first_v
        lda uni
        cmp #$FF
        bne @cmp
        lda first_v
        sta uni
        rts
@cmp:   cmp first_v
        beq @ret
        lda #$FE
        sta uni
@ret:   lda first_v
        rts

put_map:
        ldx #0
put_map_ax:
        pha
        txa
        ora #$10
        pha
        lda row
        clc
        adc first
        sta tmp
        lda #0
        sta xhi
        lda tmp
        ldx #7
@m:     asl
        rol xhi
        dex
        bne @m
        sta xlo
        lda col
        asl
        clc
        adc xlo
        pha
        lda xhi
        adc #>MAP
        tax
        pla
        ldy #VID_INCR_1
        jsr port0
        pla
        tay
        pla
        sta VID_DATA
        sty VID_DATA
        rts

expand: ldy #4
@e:     asl
        pha
        lda #0
        bcc @l
        lda #$10
@l:     sta tmp
        pla
        asl
        pha
        lda tmp
        bcc @r
        ora #$01
@r:     sta VID_DATA
        pla
        dey
        bne @e
        rts

; ============================================================================
; Data
; ============================================================================
t_title1: .byte "M I R A G E   P A T R O L", 0
t_title2: .byte "PRESS START", 0
t_title3: .byte "D-PAD: FLY   CROSS / SQUARE: FIRE", 0
t_title4: .byte "SELECT: BACK TO BASIC", 0
t_over:   .byte "G A M E   O V E R", 0
t_paused: .byte "PAUSED", 0
t_score:  .byte "SCORE", 0
t_hi:     .byte "HI", 0
t_ships:  .byte "SHIPS", 0

; The raster events (as in HILLS: one line early)
ev_line:  .byte <31, <63, <95, <127, <143, <175, <207, <239, <271, <303
ev_hi:    .byte 0, 0, 0, 0, 0, 0, 0, 0, $80, $80
ev_color: .byte SKY+1, SKY+2, SKY+3, SKY+4, SKY+4, SKY+5, SKY+6, SKY+7, SKY+8, SKY+9
ev_band:  .byte 0, 0, 0, 0, 1, 1, 1, 1, 1, 2
speed_frac: .byte $60, 0, 0,  $00, 0, 0,  $00, 0, 0     ; clouds 0.375, mountains 1, hills 2 per picture
speed_px:   .byte 0,   0, 0,  1,   0, 0,  2,   0, 0

land_colors: .byte $FF, $0F,  $47, $05,  $A3, $03,  $42, $07,  $DF, $0D,  $D4, $06
sky:      .byte $3A, $01,  $4B, $02,  $5B, $02,  $6C, $03,  $7C, $04
          .byte $8D, $05,  $9D, $06,  $AE, $07,  $BE, $08,  $CF, $09
; The sprites' 15 colors (entries 65..79), then entries 80..95: all white (a hit)
sprite_colors:
          .byte $00, $00                                    ; (0: transparent)
          .byte $FF, $0F,  $CC, $0C,  $88, $08,  $44, $04   ; 1 white, 2 light grey, 3 grey, 4 dark grey
          .byte $EF, $05,  $9F, $05,  $4A, $02,  $E3, $0F   ; 5 cyan, 6 light blue, 7 blue, 8 yellow
          .byte $92, $0F,  $22, $0E,  $12, $09,  $D4, $04   ; 9 orange, A red, B dark red, C green
          .byte $83, $02,  $3C, $09,  $6B, $0F              ; D dark green, E purple, F pink
          .byte $00, $00
          .repeat 15
          .byte $FF, $0F
          .endrep
solid_of: .byte $00, $22, $33, $44
cloud:  .byte %00000111, %10000000
        .byte %00011111, %11100000
        .byte %00111111, %11111000
        .byte %01111111, %11111100
        .byte %11111111, %11111110
        .byte %11111111, %11111111
        .byte %01111111, %11111110
        .byte %00011111, %11111000
clouds: .byte 2, 5,  1, 20,  4, 13,  3, 33,  1, 47,  5, 40,  2, 58,  6, 26
clouds_end:
img_ship:
        PIX "................................"
        PIX "........777....................."
        PIX ".......76667...................."
        PIX "......7666667..................."
        PIX "......76655567777..............."
        PIX ".....766555555666677............"
        PIX "....7765533333355566677777......"
        PIX "98AA7765333111133355555666667..."
        PIX "89AA7765333111133355555666667..."
        PIX "....7765533333355566677777......"
        PIX ".....766555555666677............"
        PIX "......76655567777..............."
        PIX "......7666667..................."
        PIX ".......76667...................."
        PIX "........777....................."
        PIX "................................"
img_ship2:
        PIX "................................"
        PIX "........777....................."
        PIX ".......76667...................."
        PIX "......7666667..................."
        PIX "......76655567777..............."
        PIX ".....766555555666677............"
        PIX "....7765533333355566677777......"
        PIX "A98.7765333111133355555666667..."
        PIX "9A8.7765333111133355555666667..."
        PIX "....7765533333355566677777......"
        PIX ".....766555555666677............"
        PIX "......76655567777..............."
        PIX "......7666667..................."
        PIX ".......76667...................."
        PIX "........777....................."
        PIX "................................"
img_bullet:
        PIX "................"
        PIX "................"
        PIX "....8899991111.."
        PIX "..88999911111111"
        PIX "..88999911111111"
        PIX "....8899991111.."
        PIX "................"
        PIX "................"
img_ebullet:
        PIX "..AAAA.."
        PIX ".AFFFFA."
        PIX "AFF11FFA"
        PIX "AF1111FA"
        PIX "AF1111FA"
        PIX "AFF11FFA"
        PIX ".AFFFFA."
        PIX "..AAAA.."
img_wisp:
        PIX "......CCCC......"
        PIX "....CCDDDDCC...."
        PIX "...CDD5555DDC..."
        PIX "..CDD511115DDC.."
        PIX "..CD51111115DC.."
        PIX ".CCDD555555DDCC."
        PIX "CDDDDDDDDDDDDDDC"
        PIX "C8D8D8D8D8D8D8DC"
        PIX "CDDDDDDDDDDDDDDC"
        PIX ".CCCCCCCCCCCCCC."
        PIX "..CC..CC..CC..CC"
        PIX "..C...C...C...C."
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "................"
img_wisp2:
        PIX "......CCCC......"
        PIX "....CCDDDDCC...."
        PIX "...CDD5555DDC..."
        PIX "..CDD511115DDC.."
        PIX "..CD51111115DC.."
        PIX ".CCDD555555DDCC."
        PIX "CDDDDDDDDDDDDDDC"
        PIX "CD8D8D8D8D8D8D8C"
        PIX "CDDDDDDDDDDDDDDC"
        PIX ".CCCCCCCCCCCCCC."
        PIX ".CC..CC..CC..CC."
        PIX ".C...C...C...C.."
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "................"
img_dart:
        PIX "................"
        PIX "............AA.."
        PIX "..........AABB.."
        PIX "........AABBB..."
        PIX "......AAABBB...."
        PIX "....AAAA99BB...."
        PIX "..AAAA99998BBBB."
        PIX "AAAA99881188BBBB"
        PIX "AAAA99881188BBBB"
        PIX "..AAAA99998BBBB."
        PIX "....AAAA99BB...."
        PIX "......AAABBB...."
        PIX "........AABBB..."
        PIX "..........AABB.."
        PIX "............AA.."
        PIX "................"
img_dart2:
        PIX "................"
        PIX "............AA.."
        PIX "..........AABB.."
        PIX "........AABBB..."
        PIX "......AAABBB...."
        PIX "....AAAA99BB...."
        PIX "..AAAA99998BBBB."
        PIX "AAAA99881188BB98"
        PIX "AAAA99881188BB89"
        PIX "..AAAA99998BBBB."
        PIX "....AAAA99BB...."
        PIX "......AAABBB...."
        PIX "........AABBB..."
        PIX "..........AABB.."
        PIX "............AA.."
        PIX "................"
img_pod:
        PIX ".....EEEEEE....."
        PIX "...EEFFFFFFEE..."
        PIX "..EFFF3333FFFE.."
        PIX ".EFF33222233FFE."
        PIX ".EF3322222233FE."
        PIX "EFF3221111223FFE"
        PIX "EF322111A11223FE"
        PIX "EF32211AAA1223FE"
        PIX "EF322111A11223FE"
        PIX "EFF3221111223FFE"
        PIX ".EF3322222233FE."
        PIX ".EFF33222233FFE."
        PIX "..EFFF3333FFFE.."
        PIX "...EEFFFFFFEE..."
        PIX ".....EEEEEE....."
        PIX "................"
img_pod2:
        PIX ".....EEEEEE....."
        PIX "...EEFFFFFFEE..."
        PIX "..EFFF3333FFFE.."
        PIX ".EFF33222233FFE."
        PIX ".EF3322222233FE."
        PIX "EFF3221111223FFE"
        PIX "EF322111B11223FE"
        PIX "EF32211BBB1223FE"
        PIX "EF322111B11223FE"
        PIX "EFF3221111223FFE"
        PIX ".EF3322222233FE."
        PIX ".EFF33222233FFE."
        PIX "..EFFF3333FFFE.."
        PIX "...EEFFFFFFEE..."
        PIX ".....EEEEEE....."
        PIX "................"
img_exp0:
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "......A........."
        PIX ".....AA.9A......"
        PIX ".....A89999....."
        PIX "......A8189....."
        PIX "....A919819....."
        PIX ".....AA81.AA...."
        PIX "......A.9A......"
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "................"
        PIX "................"
img_exp1:
        PIX "................"
        PIX "................"
        PIX "......BBB......."
        PIX "........AB......"
        PIX ".....BABBBABB..."
        PIX "...BABAA99BBB..."
        PIX "..B.AA9A88AABB.."
        PIX "...BA98888AAB..."
        PIX "....AA9989ABB..."
        PIX "...BAAA9899AB..."
        PIX "....BA999AABB..."
        PIX ".....BBBBBBB...."
        PIX "......BBB......."
        PIX "................"
        PIX "................"
        PIX "................"
img_exp2:
        PIX "......4........."
        PIX "........4..44..."
        PIX "....444B44.44..."
        PIX "..44B4B4BB4B4..."
        PIX "...44ABBBBBB44.."
        PIX "...BBAAAAAA444.."
        PIX ".4BBBA99AABBB44."
        PIX "444BBAA999AB44.4"
        PIX "4.4BB99A9ABABB4."
        PIX "..44BA9A9AAAB4.."
        PIX ".444BAA9AABB444."
        PIX "..4BBBBABBBB44.."
        PIX "...4.B4BB4B444.."
        PIX "....4.BBB4......"
        PIX "...4.444444....."
        PIX "........4......."
img_exp3:
        PIX "......4...4....."
        PIX "....4...4334...."
        PIX "..4.4.34444.4..."
        PIX "....34.44..44.4."
        PIX ".4.4.44444.44..."
        PIX ".4.444..4.44.3.4"
        PIX ".4334.44443.344."
        PIX "3..4.4.433443.4."
        PIX ".3..4.4.434.44.3"
        PIX "344..34.4..3444."
        PIX ".4.44.4.344.44.."
        PIX "...34.....4.344."
        PIX ".4.34..44..4344."
        PIX "....44434443...."
        PIX "....44.44.34...."
        PIX "......4..4......"
img_end:
.assert (VIMG & $1FFF) + (img_end - img_ship) <= $2000, error, "the images must stay in one 8 KB window of video memory"
; SID FREQ for MIDI notes 33 (A1) .. 84 (C6), PAL clock 985,248 Hz
note_lo: .byte $A9, $E0, $1B, $5A, $9C, $E2, $2D, $7B, $CF, $27, $85, $E8, $51, $C1, $37, $B4, $38, $C4, $59, $F7, $9D, $4E, $0A, $D0, $A2, $81, $6D, $67, $70, $89, $B2, $ED, $3B, $9C, $13, $A0, $45, $02, $DA, $CE, $E0, $11, $64, $DA, $76, $39, $26, $40, $89, $04, $B4, $9C
note_hi: .byte $03, $03, $04, $04, $04, $04, $05, $05, $05, $06, $06, $06, $07, $07, $08, $08, $09, $09, $0A, $0A, $0B, $0C, $0D, $0D, $0E, $0F, $10, $11, $12, $13, $14, $15, $17, $18, $1A, $1B, $1D, $1F, $20, $22, $24, $27, $29, $2B, $2E, $31, $34, $37, $3A, $3E, $41, $45
mus_bass: .byte 12, 255, 24, 255, 12, 255, 24, 19, 12, 255, 24, 255, 12, 19, 24, 255, 8, 255, 20, 255, 8, 255, 20, 15, 8, 255, 20, 255, 8, 15, 20, 255, 15, 255, 27, 255, 15, 255, 27, 22, 15, 255, 27, 255, 15, 22, 27, 255, 10, 255, 22, 255, 10, 255, 22, 17, 10, 255, 22, 255, 10, 17, 22, 255
mus_lead: .byte 24, 27, 31, 27, 24, 27, 31, 27, 36, 39, 43, 39, 36, 39, 43, 39, 20, 24, 27, 24, 20, 24, 27, 24, 32, 36, 39, 36, 32, 36, 39, 36, 27, 31, 34, 31, 27, 31, 34, 31, 39, 43, 46, 43, 39, 43, 46, 43, 22, 26, 29, 26, 22, 26, 29, 26, 34, 38, 41, 38, 34, 38, 41, 38
sine:
        .byte $00, $03, $06, $09, $0C, $10, $13, $16, $19, $1C, $1F, $22, $25, $28, $2B, $2E
        .byte $31, $33, $36, $39, $3C, $3F, $41, $44, $47, $49, $4C, $4E, $51, $53, $55, $58
        .byte $5A, $5C, $5E, $60, $62, $64, $66, $68, $6A, $6B, $6D, $6F, $70, $71, $73, $74
        .byte $75, $76, $78, $79, $7A, $7A, $7B, $7C, $7D, $7D, $7E, $7E, $7E, $7F, $7F, $7F
        .byte $7F, $7F, $7F, $7F, $7E, $7E, $7E, $7D, $7D, $7C, $7B, $7A, $7A, $79, $78, $76
        .byte $75, $74, $73, $71, $70, $6F, $6D, $6B, $6A, $68, $66, $64, $62, $60, $5E, $5C
        .byte $5A, $58, $55, $53, $51, $4E, $4C, $49, $47, $44, $41, $3F, $3C, $39, $36, $33
        .byte $31, $2E, $2B, $28, $25, $22, $1F, $1C, $19, $16, $13, $10, $0C, $09, $06, $03
        .byte $00, $FD, $FA, $F7, $F4, $F0, $ED, $EA, $E7, $E4, $E1, $DE, $DB, $D8, $D5, $D2
        .byte $CF, $CD, $CA, $C7, $C4, $C1, $BF, $BC, $B9, $B7, $B4, $B2, $AF, $AD, $AB, $A8
        .byte $A6, $A4, $A2, $A0, $9E, $9C, $9A, $98, $96, $95, $93, $91, $90, $8F, $8D, $8C
        .byte $8B, $8A, $88, $87, $86, $86, $85, $84, $83, $83, $82, $82, $82, $81, $81, $81
        .byte $81, $81, $81, $81, $82, $82, $82, $83, $83, $84, $85, $86, $86, $87, $88, $8A
        .byte $8B, $8C, $8D, $8F, $90, $91, $93, $95, $96, $98, $9A, $9C, $9E, $A0, $A2, $A4
        .byte $A6, $A8, $AB, $AD, $AF, $B2, $B4, $B7, $B9, $BC, $BF, $C1, $C4, $C7, $CA, $CD
        .byte $CF, $D2, $D5, $D8, $DB, $DE, $E1, $E4, $E7, $EA, $ED, $F0, $F4, $F7, $FA, $FD

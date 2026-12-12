; ============================================================================
; Mirage 64 — STARLANE milestone 2: docking, the station, the market, cargo
; (sw/games/starlane/station.s, included by sw/games/starlane.s)
; ============================================================================
; Docking: the station spins slowly round its axis; its slot is on the front face.
; Every frame near it, we work out where YOU are in the station's own frame (the
; same "eye" the drawing uses): across the slot (s), up the slot (r), out along
; the axis (n). Inside the drum (|n| < 135, s^2 + r^2 < 290^2) you either came in
; through the slot properly or you hit the hull:
;   - through the slot: |s| < 64, |r| < 24 (the slot is 140 x 56), your wings along
;     the slot (the station's SIDE is nearly your x: |side.x| > 0.84, either way up),
;     facing into it (its NOSE nearly at you: nose.z < -0.8), slower than 12;
;   - else: a bump (damage, bounced back).
; A guide beam (markers along the axis, a light running towards the slot) shows
; the way in. The docking computer (bought at the station) flies you there: first
; to a point 1400 out along the axis, then in, turning to match the station's spin.
; ============================================================================

S_DOCKING = 3                   ; (states after S_DEAD) the tube, coming in
S_STATION = 4                   ; docked: the station's screens
S_LAUNCH  = 5                   ; the tube, going out
T_CARGO   = 4                   ; a cargo canister

; ---- RAM ----------------------------------------------------------------------
credits  = $8720                ; (4) BCD, in tenths: 100.0 = $00 $10 $00 $00
cargo    = $8724                ; (10) tons of each good in the hold
stock    = $872E                ; (10) tons on offer at the station
pset     = $8738                ; which of the four price sets (x NGOODS)
has_scoop = $8739
has_dock = $873A
sel      = $873B                ; the row chosen on a page
page     = $873C                ; 0 market, 1 equipment, 2 status, 3 launch
sdirty   = $873D                ; 1: draw the page again
autodock = $873E                ; 1: the docking computer is flying
ad_phase = $873F                ; 0: to the point out along the axis, 1: in
bump_t   = $8740                ; frames before the hull can hurt you again
st_s     = $8741                ; (2 each) you, in the station's frame
st_r     = $8743
st_n     = $8745
btn2     = $8747                ; more buttons: bit 0 sell, bit 1 docking computer, bit 2 jump
btn2_new = $8748
btn2_old = $8749
numbuf   = $874A                 ; (4) a number (BCD)
nshown   = $874E                 ; put_bcdnum: a digit shown yet
PAGES    = 5                    ; market, equipment, status, chart, launch

; ============================================================================
; The station in flight: where you are in its frame, docking, bumps
; ============================================================================
station_logic:
        jsr near16
        bcc :+
        rts
:       jsr calc_eye            ; eye = you, in its frame
        ldx #5
:       lda eye,x
        sta st_s,x
        dex
        bpl :-
        lda bump_t
        beq :+
        dec bump_t
:       lda state
        cmp #S_PLAY
        beq :+
        rts
:       ; inside the drum? -135 < n < 135 ...
        lda st_n+1
        bmi @nneg
        bne @o2
        lda st_n
        cmp #135
        bcs @o2
        bcc @rad
@o2:    rts
@nneg:  cmp #$FF
        bne @o2
        lda st_n
        cmp #<-135
        bcc @o2
@rad:   ; ... and s^2 + r^2 < 290^2 (84100 = $014884)
        lda #MATH_MUL | MATH_SIGNED | MATH_ACC
        sta MATH_MODE
        ldx #0
@sq:    lda st_s,x
        sta MATH_A_LO
        sta MATH_B_LO
        lda st_s+1,x
        sta MATH_A_HI
        sta MATH_B_HI
        inx
        inx
        cpx #4
        bne @sq
        lda MATH_R0
        cmp #$84
        lda MATH_R1
        sbc #$48
        lda MATH_R2
        sbc #$01
        lda MATH_R3
        sbc #0
        bcs @out
        ; through the slot, lined up and slow?
        lda st_n+1              ; the front half
        bmi @bump
        ldx #eye                ; (st_s, in zero page)
        jsr abs16
        cpx #0
        bne @bump
        cmp #64
        bcs @bump
        ldx #eye+2
        jsr abs16
        cpx #0
        bne @bump
        cmp #24
        bcs @bump
        ldx #wsx                ; your wings along the slot (within ~33 degrees)
        jsr abs16
        cpx #$36
        bcc @bump
        lda wnz+1               ; facing into it (within ~37 degrees)
        cmp #$CD
        bcs @bump
        lda vel+5               ; slow (and not backwards)
        bmi @bump
        cmp #12
        bcs @bump
        jmp start_dock
@bump:  lda bump_t
        bne @out
        lda #30
        sta bump_t
        ldx #vel                ; bounced: back the way you came, the engines off
        jsr neg16
        ldx #vel+2
        jsr neg16
        ldx #vel+4
        jsr neg16
        lda #0
        sta thr
        sta thr+1
        sta autodock
        lda #<t_bump
        ldx #>t_bump
        jsr message
        lda #40
        jmp damage
@out:   rts

; eye = -(place . arrow) >> 14 for the three arrows: you, in the object's frame
calc_eye:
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
        jmp neg_u_to

; ---- The guide beam: 8 markers out along the axis, a light running in -----------
guide_beam:
        jsr near16
        bcs @r
        lda #8
        sta tmp3
@k:     ldy tmp3                ; marker k: 200 x k out (x 4 for the >> 16)
        lda beam_l-1,y
        sta MATH_A_LO
        lda beam_h-1,y
        sta MATH_A_HI
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx #0
        ldy #0
@ax:    lda wnx,y
        sta MATH_B_LO
        lda wnx+1,y
        sta MATH_B_HI
        clc
        lda wx,x
        adc MATH_R2
        sta pkx,y
        lda wx+1,x
        adc MATH_R3
        sta pkx+1,y
        inx
        inx
        inx
        inx
        iny
        iny
        cpy #6
        bne @ax
        jsr proj_pk
        bcs @n
        lda frames              ; the running light
        lsr
        lsr
        and #7
        eor #7
        clc
        adc #1
        cmp tmp3
        bne :+
        lda #PAL_FIRST + HUE_GREEN * 16 + 15
        bne :++
:       lda #PAL_FIRST + HUE_GREEN * 16 + 8
:       pha
        jsr plot
        pla
        sta VID_DATA
@n:     dec tmp3
        bne @k
@r:     rts
beam_l: .byte <800, <1600, <2400, <3200, <4000, <4800, <5600, <6400
beam_h: .byte >800, >1600, >2400, >3200, >4000, >4800, >5600, >6400

; ============================================================================
; A cargo canister: tumbles; fly into it with a fuel scoop to take it
; ============================================================================
cargo_logic:
        lda state
        cmp #S_PLAY
        bne @r
        jsr near16
        bcs @r
        ldx #wx                 ; touching? |x| < 60, |y| < 60, 0 < z < 100
        jsr abs16
        cpx #0
        bne @r
        cmp #60
        bcs @r
        ldx #wy
        jsr abs16
        cpx #0
        bne @r
        cmp #60
        bcs @r
        lda wz+1
        bne @r
        lda wz
        cmp #100
        bcs @r
        lda has_scoop
        beq @crash
        jsr hold_tons
        cmp #20
        bcs @full
        lda vel+5
        bmi :+
        cmp #20
        bcs @crash              ; (too fast: it breaks)
:       ldx obj
        ldy O_TMR,x             ; which good it holds
        lda cargo,y
        clc
        adc #1
        sta cargo,y
        lda #0
        sta O_TYPE,x
        jsr sfx_ping
        ldx obj
        ldy O_TMR,x
        lda #<t_scooped
        ldx #>t_scooped
        jmp message_good
@full:  lda #<t_full
        ldx #>t_full
        jsr message
@crash: ldx obj
        jsr wreck
        lda #5
        jmp damage
@r:     rts

; A = tons in the hold
hold_tons:
        lda #0
        ldx #NGOODS - 1
:       clc
        adc cargo,x
        dex
        bpl :-
        rts

; ---- Remove object X with a burst of debris (W: its place) ----------------------
wreck:  lda #0
        sta O_TYPE,x
        jsr near16
        bcs :+
        jsr pk_from_w
        jsr burst
:       jmp sfx_boom
pk_from_w:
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
        rts

; ---- A pirate's end: the bounty, and sometimes its cargo -------------------------
; (X: the pirate; W: its place and arrows)
pirate_end:
        ldy O_SHAPE,x           ; the bounty
        lda BOUNTY_L,y
        sta tmp
        lda BOUNTY_H,y
        sta tmp2
        jsr credit_add
        jsr rnd                 ; half of them leave a canister
        and #1
        beq @r
        lda obj
        pha
        ldx #1
@f:     lda O_TYPE,x
        beq @got
        inx
        cpx #MAXOBJ
        bne @f
        pla
        rts
@got:   stx obj
        lda #T_CARGO
        sta O_TYPE,x
        lda #SH_CANISTER
        sta O_SHAPE,x
        lda #0
        sta O_SPD,x
        sta O_AI,x
        lda #20
        sta O_HP,x
        jsr rnd                 ; tumbling
        and #3
        clc
        adc #1
        sta O_ROLL,x
        jsr rnd
        and #3
        clc
        adc #1
        sta O_PITCH,x
        jsr rnd                 ; what's in it
        and #7
        cmp #NGOODS
        bcc :+
        lda #0
:       sta O_TMR,x
        jsr store_w
        pla
        sta obj
@r:     lda #<t_bounty
        ldx #>t_bounty
        jmp message_bounty

; credits += tmp:tmp2 (BCD tenths)
credit_add:
        sed
        clc
        lda credits
        adc tmp
        sta credits
        lda credits+1
        adc tmp2
        sta credits+1
        lda credits+2
        adc #0
        sta credits+2
        lda credits+3
        adc #0
        sta credits+3
        cld
        rts
; credits -= tmp:tmp2 if there's enough: C = 1 done, C = 0 not enough
credit_sub:
        sed
        sec
        lda credits
        sbc tmp
        sta numbuf
        lda credits+1
        sbc tmp2
        sta numbuf+1
        lda credits+2
        sbc #0
        sta numbuf+2
        lda credits+3
        sbc #0
        sta numbuf+3
        cld
        bcc @r
        ldx #3
:       lda numbuf,x
        sta credits,x
        dex
        bpl :-
        sec
@r:     rts

; ============================================================================
; The docking computer: steer for you (called by flight, in play)
; ============================================================================
autopilot:
        lda btn2_new            ; CIRCLE / C: on or off
        and #2
        beq @on
        lda has_dock
        bne :+
        lda #<t_nodock
        ldx #>t_nodock
        jmp message
:       lda autodock
        eor #1
        sta autodock
        lda #0
        sta ad_phase
        lda autodock
        beq :+
        lda #<t_ad_on
        ldx #>t_ad_on
        jmp message
:       lda #<t_ad_off
        ldx #>t_ad_off
        jmp message
@on:    lda autodock
        bne :+
        rts
:       lda #0                  ; the station: object 0
        sta obj
        lda O_TYPE
        cmp #T_STATION
        bne @off
        jsr load_w
        jsr near16
        bcs @off
        lda #0
        sta roll_in
        sta pitch_in
        sta yaw_in
        sta thr_in
        jsr ap_phase
        lda thr                 ; the computer flies exactly: the velocity = the throttle,
        sta vel+4               ; along the nose (it can stop, and turn where it stands)
        lda thr+1
        sta vel+5
        lda #0
        sta vel
        sta vel+1
        sta vel+2
        sta vel+3
        rts
@off:   lda #0
        sta autodock
        rts
; The three phases: 0 to a point 1200 out on the axis, 1 turn there to face the slot,
; 2 straight in
ap_phase:
        lda ad_phase
        beq @p0
        jmp @face
@p0:    lda #<4800              ; the point (1200 out, x 4)
        ldx #>4800
        jsr out_along
        ldx #u16                ; there? (all three within 150)
        jsr abs16
        jsr near150
        bcs @go
        ldx #v16
        jsr abs16
        jsr near150
        bcs @go
        ldx #w16
        jsr abs16
        jsr near150
        bcs @go
        lda #1
        sta ad_phase
        lda #0
        sta thr
        sta thr+1
        rts
@go:    jsr ap_steer_roll       ; turn towards it (roll it above, pitch up to it)
        lda #0                  ; the speed: none while it isn't ahead (turn where we are),
        sta thr                 ; else the distance / 64, 2..16
        lda w16+1
        bmi @stop
        ldx #ai_s
        jsr abs16
        jsr ahead
        bcs @stop
        ldx #ai_r
        jsr abs16
        jsr ahead
        bcs @stop
        lda ai_n+1              ; z / 64 = (z / 256) x 4 (+ the next bits)
        cmp #4
        bcs @fast
        lda ai_n
        asl
        lda ai_n+1
        rol
        sta tmp
        lda ai_n
        asl
        asl
        lda tmp
        rol
        cmp #2
        bcs :+
        lda #2
:       cmp #16
        bcc :+
@fast:  lda #16
:       sta thr+1
        rts
@stop:  lda #0
        sta thr+1
        rts
@face:  ; aim at the slot, roll level with it; phase 1: still, phase 2: in at 6
        lda #<524               ; the slot's middle (131 out, x 4)
        ldx #>524
        jsr out_along
        lda w16+1               ; (z's sign: behind us, turn round to it)
        pha
        lda st_n+1              ; far off the axis (or past the slot): from the start
        bmi @lost
        ldx #eye                ; (eye: s, r of you in the station's frame, from station_logic)
        jsr abs16
        cpx #>400
        bcs @lost
        ldx #eye+2
        jsr abs16
        cpx #>400
        bcc @ok
@lost:  pla
        lda #0
        sta ad_phase
        rts
@ok:    jsr ap_max
        ldx #u16
        jsr scale_rate
        sta yaw_in
        ldx #v16
        jsr scale_rate
        sta pitch_in
        pla
        bpl :+
        lda #44                 ; behind: yaw round hard, towards its side
        bit ai_s+1
        bpl :++
        lda #<-44
        bne :++
:       jmp :++
:       sta yaw_in
:
        ; roll: the station's SIDE level (side.y -> 0), whichever way round
        lda wsy
        sta u16
        lda wsy+1
        sta u16+1
        lda wsx+1
        bpl :+
        ldx #u16
        jsr neg16
:       lda u16+1               ; roll = -side.y / 128, within +-40
        ldx #7
:       cmp #$80
        ror
        ror u16
        dex
        bne :-
        sta u16+1
        ldx #u16
        jsr neg16
        lda u16+1
        bmi @rn
        bne @rp
        lda u16
        cmp #40
        bcc @rs
@rp:    lda #40
        bne @rs
@rn:    cmp #$FF
        bne @rm
        lda u16
        cmp #<-40
        bcs @rs
@rm:    lda #<-40
@rs:    sta roll_in
        lda #0
        sta thr
        lda ad_phase
        cmp #2
        beq @in
        ; phase 1: lined up yet? (aim within z / 32 both ways, level with the slot)
        lda ai_n                ; u16 = z / 32
        sta u16
        lda ai_n+1
        ldx #5
:       lsr
        ror u16
        dex
        bne :-
        sta u16+1
        ldx #ai_s
        jsr abs16
        jsr below_u
        bcs @wait
        ldx #ai_r
        jsr abs16
        jsr below_u
        bcs @wait
        lda wsy                 ; the station's side level within ~4.5 degrees (|side.y| < 1280)
        sta v16
        lda wsy+1
        sta v16+1
        ldx #v16
        jsr abs16
        cpx #>1280
        bcs @wait
        lda #2
        sta ad_phase
@wait:  lda #0
        sta thr+1
        rts
@in:    lda #6
        sta thr+1
        rts
; C = 0 if A:X < 150
near150:
        cpx #0
        bne :+
        cmp #150
        rts
:       sec
        rts

; C = 0 if A:X < ai_n (z): "ahead" (within 45 degrees)
ahead:  cpx ai_n+1
        bne :+
        cmp ai_n
:       rts

; (u16, v16, w16) = place + nose x (A:X / 4), 16 bits
out_along:
        sta MATH_A_LO
        stx MATH_A_HI
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx #0
        ldy #0
@a:     lda wnx,y
        sta MATH_B_LO
        lda wnx+1,y
        sta MATH_B_HI
        clc
        lda wx,x
        adc MATH_R2
        sta u16,y
        lda wx+1,x
        adc MATH_R3
        sta u16+1,y
        inx
        inx
        inx
        inx
        iny
        iny
        cpy #6
        bne @a
        rts

; w16.. -> the steering scale: tmp3 = the top rate, w16 = the biggest of the three
ap_max: lda #44
        sta tmp3
        lda u16
        sta ai_s
        lda u16+1
        sta ai_s+1
        lda v16
        sta ai_r
        lda v16+1
        sta ai_r+1
        lda w16
        sta ai_n
        lda w16+1
        sta ai_n+1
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
:       lda ai_s                ; (the target back in u16, v16)
        sta u16
        lda ai_s+1
        sta u16+1
        lda ai_r
        sta v16
        lda ai_r+1
        sta v16+1
        rts
; turn towards (u16, v16, w16): pitch = y x top / m; roll = x x top / m (x the sign of y)
ap_steer_roll:
        lda w16+1
        pha                     ; (z's sign)
        jsr ap_max
        ldx #ai_r
        jsr scale_rate
        sta pitch_in
        pla
        bpl :+                  ; behind: pull round hard
        lda #44
        bit ai_r+1
        bpl :+
        lda #<-44
        sta pitch_in
        jmp :++
:
:       ldx #ai_s
        jsr scale_rate
        bit ai_r+1
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta roll_in
        lda ai_n                ; (z back in w16 for the throttle)
        sta w16
        lda ai_n+1
        sta w16+1
        rts

; ============================================================================
; The tube: in (docking) and out (launching), rectangles rushing past
; ============================================================================
start_dock:
        lda #S_DOCKING
        sta state
        lda #70
        sta stimer
        jsr tube_start
        lda #<t_docking
        ldx #>t_docking
        jmp message
; (docking or a hyperspace jump: the view and the panel cleared, the engines off)
tube_start:
        lda #0
        sta autodock
        sta hyp_t               ; (a countdown running when we dock: stopped)
        sta lbeam
        jsr hide_sprites
        jsr clear_view_text
        lda #DASH
        ldx #30
        ldy #C_PANEL
        jsr clear_rows
        jsr sfx_engine_off
        jmp sfx_whoosh

; every frame while docked, docking or launching (or between systems)
dock_frame:
        jsr clear_view
        lda state
        cmp #S_STATION
        bne @tube
        jmp station_frame
@tube:  lda stimer
        sec
        sbc dt
        bcs :+
        lda #0
:       sta stimer
        bne @draw
        lda state
        cmp #S_DOCKING
        bne :+
        jmp enter_station
:       cmp #S_HYPER
        bne :+
        jmp arrive
:       jmp launched
@draw:  jsr blt_wait
        lda #5
        sta tmp3
@r:     ; rectangle k: its size grows (in) or shrinks (out) with time
        lda stimer
        asl
        asl
        ldx state
        cpx #S_HYPER
        bne :+
        asl                     ; (the jump: twice as fast)
:       sta tmp
        cpx #S_LAUNCH
        bne :+
        lda #0
        sec
        sbc tmp
        sta tmp
:       lda tmp3
        asl
        asl
        asl
        asl
        asl                     ; k x 32
        sec
        sbc tmp
        and #127
        sta tmp4                ; 0..127
        clc
        adc #8
        sta tmp2                ; half its width
        lsr
        sta tmp                 ; half its height: w / 2 + w / 16
        lsr
        lsr
        lsr
        clc
        adc tmp
        sta tmp
        lda tmp4                ; nearer: brighter
        lsr
        lsr
        lsr
        clc
        adc #PAL_FIRST + HUE_STEEL * 16
        ldx state               ; (the jump: violet and cyan rings)
        cpx #S_HYPER
        bne :+
        and #15
        ldx tmp3
        ora hyp_hue - 1,x
:       sta lcol
        jsr tube_rect
        dec tmp3
        bne @r
        rts

hyp_hue: .byte PAL_FIRST + HUE_VIOLET * 16, PAL_FIRST + HUE_CYAN * 16, PAL_FIRST + HUE_VIOLET * 16
         .byte PAL_FIRST + HUE_CYAN * 16, PAL_FIRST + HUE_VIOLET * 16
; a rectangle round the middle: half width tmp2, half height tmp
tube_rect:
        sec                     ; top
        lda #160
        sbc tmp2
        sta lx0
        lda #0
        sta lx0+1
        sta lx1+1
        clc
        lda #160
        adc tmp2
        sta lx1
        bcc :+
        inc lx1+1
:       sec
        lda #88
        sbc tmp
        sta ly0
        sta ly1
        jsr line
        clc                     ; bottom
        lda #88
        adc tmp
        sta ly0
        sta ly1
        jsr line_keep
        lda lx1                 ; right side
        sta lx0
        lda lx1+1
        sta lx0+1
        sec
        lda #88
        sbc tmp
        sta ly0
        jsr line_keep
        sec                     ; left side
        lda #160
        sbc tmp2
        sta lx0
        sta lx1
        lda #0
        sta lx0+1
        sta lx1+1
        jmp line_keep
; (line swaps its ends sometimes: give it fresh copies) -- the ends as they are
line_keep:
        lda lx0
        pha
        lda lx0+1
        pha
        lda lx1
        pha
        lda lx1+1
        pha
        lda ly0
        pha
        lda ly1
        pha
        jsr line
        pla
        sta ly1
        pla
        sta ly0
        pla
        sta lx1+1
        pla
        sta lx1
        pla
        sta lx0+1
        pla
        sta lx0
        rts

sfx_whoosh:
        lda #$10
        ldx #$0D
        jmp noise

; ============================================================================
; Docked: the station's screens
; ============================================================================
enter_station:
        lda #S_STATION
        sta state
        jsr clear_world
        lda #0                  ; your ship in the hangar, turning (right of the menus)
        sta obj
        tax
        lda #T_DEMO
        sta O_TYPE,x
        lda #SH_KESTREL
        sta O_SHAPE,x
        lda #0
        sta O_SPD,x
        jsr facing_us
        lda #<225
        sta wx
        lda #>225
        sta wx+1
        lda #0
        sta wx+2
        sta wy
        sta wy+1
        sta wy+2
        sta wz+2
        lda #<420
        sta wz
        lda #>420
        sta wz+1
        jsr store_w
        jsr set_light
        lda #255                ; repaired and recharged
        sta shield
        sta energy
        lda #0
        sta ltemp
        sta overheat
        sta nlive
        sta autodock
        sta page
        sta sel
        sta hitflash
        sta msg_t
        jsr sys_prices          ; this system's prices and stock today
        jsr chart_calc          ; how far every system is from here
        jsr clear_msg           ; ("DOCKING" gone)
        jsr music_start
        lda #1
        sta sdirty
        rts

station_frame:
        jsr station_input
        lda state               ; (left: launching, or the title)
        cmp #S_STATION
        beq :+
        rts
:       lda sdirty
        beq :+
        jsr station_page
        lda #0
        sta sdirty
:       lda page
        cmp #P_CHART
        bne :+
        jmp draw_chart
:       jsr update_objects      ; (the hangar ship turns)
        jsr blt_wait
        jmp draw_objects

station_input:
        lda btn_new
        and #8                  ; ESC / SELECT: to the title (the game ends)
        beq :+
        jsr music_stop
        jmp title_start
:       lda btn_new
        and #4                  ; START / ENTER: launch
        beq :+
        jmp launch
:       lda btn_new
        and #$40                ; LEFT / RIGHT: the page
        beq :+
        dec page
        bpl @pg
        lda #PAGES - 1
        sta page
        jmp @pg
:       lda btn_new
        and #$80
        beq @ud
        inc page
        lda page
        cmp #PAGES
        bcc @pg
        lda #0
        sta page
@pg:    lda #0
        sta sel
        lda #1
        sta sdirty
        rts
@ud:    jsr page_rows           ; UP / DOWN: the row
        sta tmp
        lda btn_new
        and #$10
        beq :+
        lda sel
        beq @d
        dec sel
        jmp @d
:       lda btn_new
        and #$20
        beq @act
        lda sel
        clc
        adc #1
        cmp tmp
        bcs @d
        sta sel
@d:     lda #1
        sta sdirty
        rts
@act:   lda btn_new             ; FIRE: buy / do; SELL
        and #1
        beq @sell
        lda #1
        sta sdirty
        lda page
        bne :+
        jmp buy_good
:       cmp #1
        bne :+
        jmp buy_equip
:       cmp #P_CHART
        bne :+
        jmp set_course
:       cmp #P_LAUNCH
        bne @r
        jmp launch
@sell:  lda btn2_new
        and #1
        beq @r
        lda page
        bne @r
        lda #1
        sta sdirty
        jmp sell_good
@r:     rts
; A = how many rows the page has
page_rows:
        ldx page
        lda rows_t,x
        rts
rows_t: .byte NGOODS, NEQUIP + 1, 1, NSYS, 1

; the price of good X (today's, here) -> tmp:tmp2
good_price:
        lda price_l,x
        sta tmp
        lda price_h,x
        sta tmp2
        rts

buy_good:
        ldx sel
        lda stock,x
        beq @none
        jsr hold_tons
        cmp #20
        bcs @full
        ldx sel
        jsr good_price
        jsr credit_sub
        bcc @poor
        ldx sel
        inc cargo,x
        dec stock,x
        jmp sfx_ping
@none:  lda #<t_nostock
        ldx #>t_nostock
        jmp message
@full:  lda #<t_full
        ldx #>t_full
        jmp message
@poor:  lda #<t_poor
        ldx #>t_poor
        jmp message
sell_good:
        ldx sel
        lda cargo,x
        beq @r
        dec cargo,x
        inc stock,x
        jsr good_price
        jsr credit_add
        jmp sfx_ping
@r:     rts
buy_equip:
        ldx sel
        cpx #NEQUIP
        bne :+
        jmp buy_fuel
:       lda has_scoop,x
        bne @have
        lda EQUIP_PL,x
        sta tmp
        lda EQUIP_PH,x
        sta tmp2
        jsr credit_sub
        bcc @poor
        ldx sel
        lda #1
        sta has_scoop,x
        jmp sfx_ping
@have:  lda #<t_have
        ldx #>t_have
        jmp message
@poor:  lda #<t_poor
        ldx #>t_poor
        jmp message

; ---- Drawing a page ---------------------------------------------------------------
station_page:
        lda page                ; (the chart's cursor: only on the chart)
        cmp #P_CHART
        beq :+
        jsr hide_sprites
:       lda #0                  ; the menus, over the view (rows 0..20; 3: messages)
        ldx #3
        ldy #$01
        jsr clear_rows
        lda #4
        ldx #DASH
        ldy #$01
        jsr clear_rows
        lda #0                  ; the tabs
        ldx #1
        jsr txt_at
        ldx #0
@t:     cpx page
        bne :+
        lda #C_TITLE
        bne :++
:       lda #$0B                ; (dark grey)
:       sta pcolor
        stx tmp4
        lda stab_l,x
        ldy stab_h,x
        tax
        tya
        jsr puts_xa
        ldx #2
        jsr spaces
        ldx tmp4
        inx
        cpx #PAGES
        bne @t
        jsr station_panel
        lda page
        bne :+
        jmp page_market
:       cmp #1
        bne :+
        jmp page_equip
:       cmp #2
        bne :+
        jmp page_status
:       cmp #P_CHART
        bne :+
        jmp page_chart
:       lda #8
        ldx #4
        jsr txt_at
        lda #C_MSG
        sta pcolor
        lda #<t_launch
        ldx #>t_launch
        jmp puts_ax
stab_l: .byte <t_tab0, <t_tab1, <t_tab2, <t_tab4, <t_tab3
stab_h: .byte >t_tab0, >t_tab1, >t_tab2, >t_tab4, >t_tab3

page_market:
        lda #4
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_mhead
        ldx #>t_mhead
        jsr puts_ax
        ldx #0
@g:     stx tmp4
        txa
        clc
        adc #6
        ldx #0
        jsr txt_at
        ldx tmp4
        jsr row_color
        lda #' '
        cpx sel
        bne :+
        lda #'>'
:       jsr putc
        lda GOOD_L,x            ; its name, then spaces to column 12
        ldy GOOD_H,x
        tax
        tya
        jsr puts_xa
        tya                     ; (puts leaves Y = the length)
        sta tmp3
:       lda tmp3
        cmp #11
        bcs :+
        lda #' '
        jsr putc
        inc tmp3
        jmp :-
:       ldx tmp4
        jsr good_price
        jsr put_price
        ldx #2
        jsr spaces
        ldx tmp4
        lda stock,x
        jsr put_dec2
        ldx #4
        jsr spaces
        ldx tmp4
        lda cargo,x
        jsr put_dec2
        ldx tmp4
        inx
        cpx #NGOODS
        bne @g
        lda #17
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_hold
        ldx #>t_hold
        jsr puts_ax
        jsr hold_tons
        jsr put_dec2
        lda #<t_of20
        ldx #>t_of20
        jsr puts_ax
        lda #19
        ldx #1
        jsr txt_at
        lda #<t_mhelp
        ldx #>t_mhelp
        jmp puts_ax

page_equip:
        lda #4
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_ehead
        ldx #>t_ehead
        jsr puts_ax
        ldx #0
@e:     stx tmp4
        txa
        asl
        clc
        adc #6
        ldx #0
        jsr txt_at
        ldx tmp4
        jsr row_color
        lda #' '
        cpx sel
        bne :+
        lda #'>'
:       jsr putc
        lda EQUIP_NL,x
        ldy EQUIP_NH,x
        tax
        tya
        jsr puts_xa
        tya
        sta tmp3
:       lda tmp3
        cmp #18
        bcs :+
        lda #' '
        jsr putc
        inc tmp3
        jmp :-
:       ldx tmp4
        lda has_scoop,x
        beq :+
        lda #<t_fitted
        ldx #>t_fitted
        jsr puts_ax
        jmp @n
:       lda EQUIP_PL,x
        sta tmp
        lda EQUIP_PH,x
        sta tmp2
        jsr put_price
@n:     ldx tmp4
        inx
        cpx #NEQUIP
        bne @e
        lda #6 + 2 * NEQUIP     ; fuel: what's in the tank, the price to fill it
        ldx #0
        jsr txt_at
        ldx #NEQUIP
        jsr row_color
        lda #' '
        cpx sel
        bne :+
        lda #'>'
:       jsr putc
        lda #<t_fuel
        ldx #>t_fuel
        jsr puts_ax
        lda fuel
        jsr put_tenths
        lda #<t_ly
        ldx #>t_ly
        jsr puts_ax
        lda #6 + 2 * NEQUIP
        ldx #19
        jsr txt_at
        lda #FUEL_MAX
        sec
        sbc fuel
        bne :+
        lda #<t_tfull
        ldx #>t_tfull
        jsr puts_ax
        jmp @h
:       asl                     ; (FUEL_PRICE: 2)
        sta u16
        lda #0
        sta u16+1
        jsr bin_bcd
        lda numbuf
        sta tmp
        lda numbuf+1
        sta tmp2
        jsr put_price
@h:     lda #19
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_ehelp
        ldx #>t_ehelp
        jmp puts_ax

page_status:
        lda #2                  ; where we are
        jsr st_label
        lda #C_TITLE
        sta pcolor
        ldy cursys
        jsr put_sysname
        lda #3
        jsr st_label
        ldy cursys
        jsr put_ecosec
        lda #4                  ; fuel, the course
        jsr st_label
        lda #$01
        sta pcolor
        lda fuel
        jsr put_tenths
        lda #<t_ly
        ldx #>t_ly
        jsr puts_ax
        lda #5
        jsr st_label
        lda #$01
        sta pcolor
        ldy dest
        cpy cursys
        beq :+
        jsr put_sysname
        jmp :++
:       lda #<t_none
        ldx #>t_none
        jsr puts_ax
:       lda #6                  ; kills, waves
        jsr st_label
        lda #$01
        sta pcolor
        lda kills+1
        jsr put_bcd
        lda kills
        jsr put_bcd
        lda #7
        jsr st_label
        lda #$01
        sta pcolor
        lda wave
        jsr put_dec2
        lda #C_LABEL
        sta pcolor
        lda #9                  ; the cargo
        ldx #1
        jsr txt_at
        lda #<t_scargo
        ldx #>t_scargo
        jsr puts_ax
        lda #10
        sta tmp3                ; (the row)
        ldx #0
@c:     stx tmp4
        lda cargo,x
        beq @cn
        lda tmp3
        ldx #3
        jsr txt_at
        ldx tmp4
        lda cargo,x
        jsr put_dec2
        lda #<t_tons
        ldx #>t_tons
        jsr puts_ax
        ldx tmp4
        lda GOOD_L,x
        ldy GOOD_H,x
        tax
        tya
        jsr puts_xa
        inc tmp3
@cn:    ldx tmp4
        inx
        cpx #NGOODS
        bne @c
        rts

; row A's label (from st_lab_l/h by row - 2), in grey at column 1
st_label:
        pha
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        pla
        tax
        lda st_lab_l - 2,x
        ldy st_lab_h - 2,x
        tax
        tya
        jmp puts_xa
st_lab_l: .byte <t_ssys, <t_seco, <t_sfuel, <t_scourse, <t_skills, <t_swave
st_lab_h: .byte >t_ssys, >t_seco, >t_sfuel, >t_scourse, >t_skills, >t_swave

spaces: lda #' '
        jsr putc
        dex
        bne spaces
        rts
row_color:                      ; the chosen row yellow, the others white (X = the row)
        lda #C_TITLE
        cpx sel
        beq :+
        lda #$01
:       sta pcolor
        rts

station_panel:
        lda #DASH
        ldx #30
        ldy #C_PANEL
        jsr clear_rows
        lda #23
        ldx #2
        jsr txt_at
        lda #C_GOOD
        sta pcolor
        lda #<t_docked
        ldx #>t_docked
        jsr puts_ax
        ldy cursys
        jsr put_sysname
        lda #<t_station
        ldx #>t_station
        jsr puts_ax
        lda #25
        ldx #2
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_credits
        ldx #>t_credits
        jsr puts_ax
        lda #C_PANEL
        sta pcolor
        jsr put_credits
        lda #27
        ldx #2
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_shelp1
        ldx #>t_shelp1
        jsr puts_ax
        lda #28
        ldx #2
        jsr txt_at
        lda #<t_shelp2
        ldx #>t_shelp2
        jmp puts_ax

; ---- Numbers: BCD prices and credits ----------------------------------------------
; tmp:tmp2 (BCD tenths, 999.9 at most) as "nnn.n", 5 wide
put_price:
        lda tmp2
        sta numbuf+1
        lda tmp
        sta numbuf
        lda #0
        sta numbuf+2
        sta numbuf+3
        lda #3                  ; digits before the point: 3
        jmp put_bcdnum
; the credits, as "nnnnnnn.n" without the leading zeros (7 digits before the point)
put_credits:
        ldx #3
:       lda credits,x
        sta numbuf,x
        dex
        bpl :-
        lda #7
; numbuf (4 BCD bytes, low first: the last digit is tenths), A digits before the point
; (spaces for leading zeros)
put_bcdnum:
        sta tmp3
        lda #0
        sta nshown              ; 1 once a digit has been shown
        lda tmp3                ; the digit to start with: 8 digits in all, from the top
        clc
        adc #1                  ; (A + the tenths)
        sta gm_tmp
        lda #8
        sec
        sbc gm_tmp
        sta gm_tmp              ; digits to skip
        ldx #7                  ; digit 7 = the top one
@d:     txa
        lsr
        tay
        lda numbuf,y
        bcs :+                  ; odd digit: the high half
        and #15
        jmp :++
:       lsr
        lsr
        lsr
        lsr
:       sta tmp
        lda gm_tmp
        beq @show
        dec gm_tmp
        jmp @nx
@show:  cpx #1                  ; the last digit before the point: always shown
        beq @dig
        cpx #0
        beq @frac
        lda tmp
        ora nshown
        bne @dig
        lda #' '
        jsr putc
        jmp @nx
@frac:  lda #'.'
        jsr putc
@dig:   lda #1
        sta nshown
        lda tmp
        ora #'0'
        jsr putc
@nx:    dex
        bpl @d
        rts

; a message with a good's name (Y = the good): "<text> <good>"
message_good:
        sta ptr
        stx ptr+1
        ldx #0                  ; copy the text, then the name, into numbuf.. (a line)
        ldy #0
:       lda (ptr),y
        beq :+
        sta msgbuf,x
        inx
        iny
        bne :-
:       ldy obj
        lda O_TMR,y
        tay
        lda GOOD_L,y
        sta ptr
        lda GOOD_H,y
        sta ptr+1
        ldy #0
:       lda (ptr),y
        sta msgbuf,x
        beq :+
        inx
        iny
        bne :-
:       lda #<msgbuf
        ldx #>msgbuf
        jmp message
; the bounty message: "BOUNTY nnn.n CR" (tmp:tmp2)
message_bounty:
        lda tmp
        sta numbuf
        lda tmp2
        sta numbuf+1
        ldx #0
        ldy #0
:       lda t_bounty,y
        beq :+
        sta msgbuf,x
        inx
        iny
        bne :-
:       lda numbuf+1            ; hundreds, tens, ones, ".", tenths (no leading zeros)
        lsr
        lsr
        lsr
        lsr
        beq :+
        ora #'0'
        sta msgbuf,x
        inx
:       lda numbuf+1
        and #15
        ora #'0'
        sta msgbuf,x
        inx
        lda numbuf
        lsr
        lsr
        lsr
        lsr
        ora #'0'
        sta msgbuf,x
        inx
        lda #'.'
        sta msgbuf,x
        inx
        lda numbuf
        and #15
        ora #'0'
        sta msgbuf,x
        inx
        ldy #0
:       lda t_cr,y
        sta msgbuf,x
        beq :+
        inx
        iny
        bne :-
:       lda #<msgbuf
        ldx #>msgbuf
        jmp message
msgbuf  = $8760                 ; (40) a message put together

; ---- Launch ---------------------------------------------------------------------
launch: lda #S_LAUNCH
        sta state
        lda #70
        sta stimer
        jsr hide_sprites
        jsr music_stop
        jsr clear_world
        jsr clear_view_text
        lda #DASH
        ldx #30
        ldy #C_PANEL
        jsr clear_rows
        jsr sfx_whoosh
        lda #<t_launching
        ldx #>t_launching
        jmp message
; out of the tube: the station right behind us, its slot facing the way we fly
launched:
        lda #0
        sta obj
        tax
        lda #T_STATION
        sta O_TYPE,x
        lda #SH_STATION
        sta O_SHAPE,x
        lda #0
        sta O_SPD,x
        ldx #17                 ; arrows: side +x, roof +y, nose +z
        lda #0
:       sta wsx,x
        dex
        bpl :-
        lda #$40
        sta wsx+1
        sta wry+1
        sta wnz+1
        lda #0
        sta wx
        sta wx+1
        sta wx+2
        sta wy
        sta wy+1
        sta wy+2
        lda #<-420
        sta wz
        lda #>-420
        sta wz+1
        lda #$FF
        sta wz+2
        jsr store_w
        jsr planet_launch       ; (its planet, behind the station)
        ldx #0                  ; dust
@d:     stx vi
        lda #1
        sta P_K,x
        jsr new_dust
        jsr store_pk
        ldx vi
        inx
        cpx #NDUST
        bne @d
        ldx #8
        lda #0
:       sta vel,x
        dex
        bpl :-
        lda #$0C                ; out at 12
        sta vel+5
        sta thr+1
        lda #0
        sta thr
        sta newton
        lda #S_PLAY
        sta state
        lda #200                ; a little peace before the next wave
        sta stimer
        lda #30
        sta bump_t
        jsr cockpit_static
        jsr sfx_engine_on
        lda #<t_launched
        ldx #>t_launched
        jmp message

; ---- A new game: 100.0 credits, an empty hold, no equipment ----------------------
new_commander:
        lda #0
        ldx #(msgbuf - credits) - 1
:       sta credits,x
        dex
        bpl :-
        lda #$10                ; 100.0 = 1000 tenths: BCD $00 $10 $00 $00
        sta credits+1
        lda #FUEL_MAX           ; (cursys, dest: 0 = HAVEN)
        sta fuel
        rts

; ============================================================================
; Text
; ============================================================================
t_bump:     .byte "HULL CONTACT", 0
t_docking:  .byte "DOCKING", 0
t_launching: .byte "LAUNCHING", 0
t_launched: .byte "LAUNCHED. GOOD HUNTING", 0
t_scooped:  .byte "CARGO SCOOPED: ", 0
t_full:     .byte "CARGO HOLD FULL", 0
t_bounty:   .byte "BOUNTY ", 0
t_cr:       .byte " CR", 0
t_nodock:   .byte "NO DOCKING COMPUTER", 0
t_ad_on:    .byte "DOCKING COMPUTER ON", 0
t_ad_off:   .byte "DOCKING COMPUTER OFF", 0
t_tab0:     .byte "MARKET", 0
t_tab1:     .byte "EQUIP", 0
t_tab2:     .byte "STATUS", 0
t_tab3:     .byte "LAUNCH", 0
t_tab4:     .byte "CHART", 0
t_launch:   .byte "CROSS / SPACE / ENTER: LAUNCH", 0
t_mhead:    .byte "GOODS        PRICE  HERE  HOLD", 0
t_mhelp:    .byte "CROSS/SPACE: BUY  SQUARE/BKSP: SELL", 0
t_hold:     .byte "HOLD ", 0
t_of20:     .byte " OF 20 T", 0
t_ehead:    .byte "EQUIPMENT            PRICE", 0
t_ehelp:    .byte "CROSS/SPACE: BUY", 0
t_fitted:   .byte "FITTED", 0
t_ssys:     .byte "SYSTEM    ", 0
t_seco:     .byte "ECONOMY   ", 0
t_sfuel:    .byte "FUEL      ", 0
t_scourse:  .byte "COURSE    ", 0
t_skills:   .byte "KILLS     ", 0
t_swave:    .byte "WAVES     ", 0
t_none:     .byte "NONE", 0
t_scargo:   .byte "CARGO", 0
t_tons:     .byte " T ", 0
t_docked:   .byte "DOCKED AT ", 0
t_credits:  .byte "CREDITS ", 0
t_shelp1:   .byte "LEFT/RIGHT: PAGE  UP/DOWN: CHOOSE", 0
t_shelp2:   .byte "START/ENTER: LAUNCH  SELECT/ESC: QUIT", 0
t_nostock:  .byte "NONE FOR SALE", 0
t_poor:     .byte "NOT ENOUGH CREDITS", 0
t_have:     .byte "ALREADY FITTED", 0

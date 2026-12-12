; ============================================================================
; Mirage 64 — STARLANE milestone 3: the galaxy, the chart, hyperspace, planets
; (sw/games/starlane/galaxy.s, included by sw/games/starlane.s)
; ============================================================================
; The galaxy: 64 star systems, made when the game is built (make_starlane_data.py,
; from a fixed seed): each a place on the chart (x 0..255, y 0..127, a unit = 0.2
; light years), an economy (what it makes cheaply, what it pays well for), its
; security (how many pirates come), a name, and a planet.
;
; The distance between two systems in tenths of a light year: isqrt(4 x (dx^2 +
; dy^2)): the math unit adds the two squares, then a 12-step square root. A full
; tank holds 7.0 light years; fuel costs FUEL_PRICE a tenth, at any station.
;
; At a station: the CHART page shows the galaxy (a dot a system, the range of your
; fuel as a circle); UP/DOWN goes through the systems nearest first, FIRE sets the
; course. In flight, L1 (or H) starts the jump: 3 seconds' countdown (L1 again
; stops it), if the course is set, there's fuel, and nothing big is within 2048
; units (the station or a pirate: the drive won't start next to a mass). Then the
; tube (its rings violet and cyan), and the new system: its station ahead, its
; planet beyond it, its own prices and pirates.
;
; The planet: one object (number 1) that is drawn, not turned (a ball looks the
; same from everywhere). Its middle and radius are projected like a far object's
; (its place / 256), then it is two SPANS jobs (or one a band): the disc, dark,
; then the lit part over it. The lit part is the disc cut by a second disc, moved
; towards the light by r x (1 + light.z): the light behind you, the two discs are
; one (full); the light behind the planet, they barely touch (a thin crescent).
; A row's half width comes from a table made for this radius (x^2 + d^2 <= r^2,
; walked down row by row: no square roots).
; ============================================================================

T_PLANET = 5
S_HYPER  = 6                    ; (after S_LAUNCH) the tube, between systems
P_CHART  = 3                    ; the station's pages: 0 market, 1 equipment, 2 status,
P_LAUNCH = 4                    ;   3 chart, 4 launch
MAP_X    = 32                   ; the chart on the picture: its corner
MAP_Y    = 20
HYP_FRAMES = 180                ; the countdown: 3 seconds
LOCK_UNITS = 8                  ; (x 256) nothing within 2048 units for a jump

; ---- RAM ----------------------------------------------------------------------
cursys  = $8755                 ; the system we are in
dest    = $8756                 ; the course (= cursys: none)
fuel    = $8757                 ; tenths of a light year
hyp_t   = $8758                 ; frames till the jump (0: none counting)
dest_d  = $8759                 ; the course's length (tenths of a light year)
sys_wv  = $875A                 ; waves since we came into this system
gi      = $875B                 ; a loop's count
csel    = $875C                 ; the system chosen on the chart
price_l = $8790                 ; (NGOODS) today's prices (BCD tenths)
price_h = $879A
dist_l  = $87A4                 ; (NSYS each) how far each system is from here
dist_h  = $87E4
order   = $8824                 ; (NSYS) the systems, nearest first
pcx     = $8870                 ; (2) the planet's middle on the picture
pcy     = $8872                 ; (2)
prad    = $8874                 ; its radius (pixels, 2..255)
pox     = $8875                 ; (2) the lit disc's offset
poy     = $8877                 ; (2)
pband   = $8879                 ; (2) a band's height
pbs     = $887B                 ; (2) the band's first row
prt     = $887D                 ; the planet's rows on the picture
prb     = $887E
pcol    = $887F                 ; its colors: the lit ...
pdark   = $8880                 ; ... and the dark (the band's)
pjob    = $8881                 ; 0: the dark disc, 1: the lit part
wtab    = $8900                 ; (256) the disc's half width, by rows from the middle

; ============================================================================
; Numbers
; ============================================================================
; numbuf (4 BCD bytes) = u16 (binary; u16 is used up)
bin_bcd:
        lda #0
        sta numbuf
        sta numbuf+1
        sta numbuf+2
        sta numbuf+3
        ldx #16
        sed
:       asl u16
        rol u16+1
        lda numbuf
        adc numbuf
        sta numbuf
        lda numbuf+1
        adc numbuf+1
        sta numbuf+1
        lda numbuf+2
        adc numbuf+2
        sta numbuf+2
        dex
        bne :-
        cld
        rts

; A (binary tenths) as "nn.n"; put_tenths16: u16
put_tenths:
        sta u16
        lda #0
        sta u16+1
put_tenths16:
        jsr bin_bcd
        lda #2
        jmp put_bcdnum

; u16 = floor(sqrt(t32)), t32 up to 24 bits (used up): two bits at a time
isqrt:  lda #0
        sta u16
        sta u16+1
        sta v16                 ; v16: the remainder
        sta v16+1
        ldx #12
@l:     ldy #2
:       asl t32
        rol t32+1
        rol t32+2
        rol v16
        rol v16+1
        dey
        bne :-
        lda u16                 ; w16 = the root so far x 4 + 1
        asl
        sta w16
        lda u16+1
        rol
        sta w16+1
        asl w16
        rol w16+1
        lda w16
        ora #1
        sta w16
        asl u16                 ; the root x 2
        rol u16+1
        sec                     ; the remainder >= w16: take it, a 1 bit
        lda v16
        sbc w16
        tay
        lda v16+1
        sbc w16+1
        bcc :+
        sta v16+1
        sty v16
        inc u16
:       dex
        bne @l
        rts

; u16 = the distance from here to system X, tenths of a light year
sys_dist:
        ldy cursys
        lda SYS_X,x
        sec
        sbc SYS_X,y
        bcs :+
        eor #$FF
        adc #1
:       sta tmp
        lda SYS_Y,x
        sec
        sbc SYS_Y,y
        bcs :+
        eor #$FF
        adc #1
:       sta tmp2
        lda #MATH_MUL | MATH_ACC  ; dx^2 + dy^2 (writing the mode clears the sum)
        sta MATH_MODE
        lda #0
        sta MATH_A_HI
        lda tmp
        sta MATH_A_LO
        sta MATH_B_LO
        lda #0
        sta MATH_B_HI           ; go
        lda tmp2
        sta MATH_A_LO
        sta MATH_B_LO
        lda #0
        sta MATH_B_HI           ; go: added
        lda MATH_R0
        sta t32
        lda MATH_R1
        sta t32+1
        lda MATH_R2
        sta t32+2
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        ldx #2                  ; x 4
:       asl t32
        rol t32+1
        rol t32+2
        dex
        bne :-
        jmp isqrt

; ============================================================================
; At the station: today's prices, the chart
; ============================================================================
; prices: this economy's, each moved by -8..+7 sixty-fourths; stock: its base + 0..7
sys_prices:
        ldx cursys
        lda SYS_ECO,x
        asl                     ; x NGOODS (10)
        sta tmp4
        asl
        asl
        clc
        adc tmp4
        sta tmp4
        ldx #0
@g:     stx gi
        txa
        clc
        adc tmp4
        tay
        jsr rnd
        and #7
        clc
        adc ECOSTOCK,y
        sta stock,x
        lda ECOP_L,y
        sta u16
        lda ECOP_H,y
        sta u16+1
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        lda u16
        sta MATH_A_LO
        lda u16+1
        sta MATH_A_HI
        jsr rnd
        and #15
        sec
        sbc #8
        sta MATH_B_LO
        lda #0
        sbc #0                  ; (the sign: C from the subtraction)
        sta MATH_B_HI           ; go: price x (-8..7)
        lda MATH_R0             ; / 64: (x 4) / 256
        sta t32
        lda MATH_R1
        sta t32+1
        lda MATH_R2
        sta t32+2
        ldx #2
:       asl t32
        rol t32+1
        rol t32+2
        dex
        bne :-
        clc
        lda u16
        adc t32+1
        sta u16
        lda u16+1
        adc t32+2
        sta u16+1
        jsr bin_bcd
        ldx gi
        lda numbuf
        sta price_l,x
        lda numbuf+1
        sta price_h,x
        inx
        cpx #NGOODS
        bne @g
        rts

; every system's distance from here, and the order nearest first (insertion sort)
chart_calc:
        ldx #0
@d:     stx gi
        jsr sys_dist
        ldx gi
        lda u16
        sta dist_l,x
        lda u16+1
        sta dist_h,x
        txa
        sta order,x
        inx
        cpx #NSYS
        bne @d
        ldx #1
@i:     stx gi
        lda order,x
        sta tmp
        tay
        lda dist_l,y
        sta w16
        lda dist_h,y
        sta w16+1
        txa
        tay
@j:     dey
        bmi @put
        lda order,y
        tax
        lda w16                 ; ours >= this one: here
        cmp dist_l,x
        lda w16+1
        sbc dist_h,x
        bcs @put
        txa
        sta order+1,y
        jmp @j
@put:   lda tmp
        sta order+1,y
        ldx gi
        inx
        cpx #NSYS
        bne @i
        rts

; FIRE on the chart: the course to the chosen system
set_course:
        ldx sel
        bne :+
        lda #<t_here
        ldx #>t_here
        jmp message
:       lda order,x
        tay
        lda dist_h,y
        bne @far
        lda dist_l,y
        cmp #FUEL_MAX + 1
        bcs @far
        sta dest_d
        sty dest
        jsr sfx_ping
        lda #<t_course
        ldx #>t_course
        ldy dest
        jmp message_sys
@far:   lda #<t_toofar
        ldx #>t_toofar
        jmp message

; FIRE on the fuel row: fill the tank
buy_fuel:
        lda #FUEL_MAX
        sec
        sbc fuel
        beq @full
        .assert FUEL_PRICE = 2, error, "buy_fuel: price x 2"
        asl
        sta u16
        lda #0
        sta u16+1
        jsr bin_bcd
        lda numbuf
        sta tmp
        lda numbuf+1
        sta tmp2
        jsr credit_sub
        bcc @poor
        lda #FUEL_MAX
        sta fuel
        jmp sfx_ping
@full:  lda #<t_tankfull
        ldx #>t_tankfull
        jmp message
@poor:  lda #<t_poor
        ldx #>t_poor
        jmp message

; ---- The chart page's words ----------------------------------------------------
page_chart:
        lda #1                  ; fuel, and what FIRE does
        ldx #1
        jsr txt_at
        lda #C_LABEL
        sta pcolor
        lda #<t_fuel
        ldx #>t_fuel
        jsr puts_ax
        lda #$01
        sta pcolor
        lda fuel
        jsr put_tenths
        lda #C_LABEL
        sta pcolor
        lda #<t_lyhelp
        ldx #>t_lyhelp
        jsr puts_ax
        ldx sel                 ; the chosen system: its name, how far
        lda order,x
        sta csel
        lda #19
        ldx #1
        jsr txt_at
        lda #C_TITLE
        sta pcolor
        ldy csel
        jsr put_sysname
        lda #' '
        jsr putc
        lda sel
        bne :+
        lda #C_GOOD
        sta pcolor
        lda #<t_youhere
        ldx #>t_youhere
        jsr puts_ax
        jmp @eco
:       ldy csel                ; within the fuel we have: green; else red
        ldx #C_BAD
        lda dist_h,y
        bne :+
        lda fuel
        cmp dist_l,y
        bcc :+
        ldx #C_GOOD
:       stx pcolor
        lda dist_l,y
        sta u16
        lda dist_h,y
        sta u16+1
        jsr put_tenths16
        lda #<t_ly
        ldx #>t_ly
        jsr puts_ax
@eco:   lda #20
        ldx #1
        jsr txt_at
        ldy csel
        jsr put_ecosec
        lda #21                 ; the course
        ldx #1
        jsr txt_at
        lda dest
        cmp cursys
        bne :+
        lda #C_LINE
        sta pcolor
        lda #<t_nocourse
        ldx #>t_nocourse
        jmp puts_ax
:       lda #C_GOOD
        sta pcolor
        lda #<t_course
        ldx #>t_course
        jsr puts_ax
        ldy dest
        jmp put_sysname

; the name of system Y
put_sysname:
        lda SYS_NL,y
        ldx SYS_NH,y
        jmp puts_ax
; "ECONOMY, SECURITY" of system Y (security: lawless red .. secure green)
put_ecosec:
        sty tmp4
        lda #C_LABEL
        sta pcolor
        lda SYS_ECO,y
        tay
        lda ECO_NL,y
        ldx ECO_NH,y
        jsr puts_ax
        lda #','
        jsr putc
        lda #' '
        jsr putc
        ldy tmp4
        ldx SYS_SEC,y
        lda sec_col,x
        sta pcolor
        lda SEC_NL,x
        ldy SEC_NH,x
        tax
        tya
        jmp puts_xa
sec_col: .byte C_BAD, C_WARN, $01, C_PANEL, C_GOOD

; ---- The chart itself (every frame, on the picture) -------------------------------
draw_chart:
        jsr blt_wait
        ldx cursys              ; the course: a line from here
        lda dest
        cmp cursys
        beq @circ
        lda SYS_X,x
        clc
        adc #MAP_X
        sta lx0
        lda #0
        adc #0
        sta lx0+1
        lda SYS_Y,x
        clc
        adc #MAP_Y
        sta ly0
        ldy dest
        lda SYS_X,y
        clc
        adc #MAP_X
        sta lx1
        lda #0
        adc #0
        sta lx1+1
        lda SYS_Y,y
        clc
        adc #MAP_Y
        sta ly1
        lda #PAL_FIRST + HUE_GOLD * 16 + 9
        sta lcol
        jsr line
        jsr blt_wait
@circ:  jsr range_circle
        ldx #0                  ; the systems: 2 x 2 dots, in their planets' colors
@s:     stx gi
        lda SYS_X,x
        clc
        adc #MAP_X
        sta lx0
        lda #0
        adc #0
        sta lx0+1
        lda SYS_Y,x
        clc
        adc #MAP_Y
        sta ly0
        lda SYS_HUE,x
        ora #13
        cpx cursys
        bne :+
        lda #1                  ; (here: white)
:       jsr plot2
        ldx gi
        inx
        cpx #NSYS
        bne @s
        ; the cursor (sprite 0, the crosshair) on the chosen one
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #STEP1 | ^VRAM_SPRITES
        jsr port0
        lda #<(SPRI_CROSS >> 5)
        sta VID_DATA
        lda #(SPRI_CROSS >> 13) & 15
        sta VID_DATA
        ldx csel
        lda SYS_X,x
        clc
        adc #MAP_X - 7 + 1      ; (the dot's middle)
        sta VID_DATA
        lda #0
        adc #0
        sta VID_DATA
        lda SYS_Y,x
        clc
        adc #MAP_Y - 7 + 1
        sta VID_DATA
        lda #0
        sta VID_DATA
        lda #SZ_FRONT
        sta VID_DATA
        lda #(SS_16 << 6) | (SS_16 << 4) | (2 + HUE_GREEN)
        sta VID_DATA
        rts

; a 2 x 2 dot of color A at (lx0, ly0)
plot2:  pha
        jsr plot
        pla
        sta VID_DATA            ; (the port moved on: the pixel to the right)
        pha
        inc ly0
        jsr plot
        pla
        sta VID_DATA
        rts

; the fuel's reach round here: a circle of radius fuel / 2 (midpoint, 8 points a step)
range_circle:
        ldx cursys
        lda SYS_X,x
        clc
        adc #MAP_X
        sta pcx
        lda #0
        adc #0
        sta pcx+1
        lda SYS_Y,x
        clc
        adc #MAP_Y
        sta pcy
        lda fuel
        lsr
        bne :+
        rts
:       sta tmp3                ; x
        lda #0
        sta tmp4                ; y
        lda #1                  ; err = 1 - r
        sec
        sbc tmp3
        sta w16
        lda #0
        sbc #0
        sta w16+1
@l:     lda tmp4
        cmp tmp3
        beq :+
        bcs @r
:       lda tmp3                ; the 8 points (x, y) ...
        ldx tmp4
        jsr cpt4
        lda tmp4                ; ... and (y, x)
        ldx tmp3
        jsr cpt4
        inc tmp4
        lda w16+1
        bpl @ge
        lda tmp4                ; err < 0: err += 2y + 1
        asl
        sec
        adc w16
        sta w16
        bcc @l
        inc w16+1
        jmp @l
@ge:    dec tmp3                ; else x--, err += 2 (y - x) + 1 (signed)
        lda tmp4
        sec
        sbc tmp3
        asl
        ora #1
        ldx #0
        cmp #$80
        bcc :+
        dex
:       clc
        adc w16
        sta w16
        txa
        adc w16+1
        sta w16+1
        jmp @l
@r:     rts
; four points (+-A, +-X) round (pcx, pcy)
cpt4:   sta gm_tmp
        stx tmp2
        jsr cpt2
        lda gm_tmp
        eor #$FF
        clc
        adc #1
        sta gm_tmp
        ldx tmp2
cpt2:   lda tmp2                ; (gm_tmp, +X) and (gm_tmp, -X)
        jsr cpt
        lda tmp2
        eor #$FF
        clc
        adc #1
; one point (gm_tmp, A) from the middle (both signed), if it is on the picture
cpt:    tax
        clc
        adc pcy
        sta ly0
        txa
        bmi @neg
        lda ly0                 ; dy >= 0: below the bottom?
        cmp #VIEW_H
        bcs @no
        bcc @x
@neg:   bcc @no                 ; dy < 0 and no carry: above the top
@x:     lda gm_tmp
        ldx #0
        cmp #$80
        bcc :+
        dex
:       clc
        adc pcx
        sta lx0
        txa
        adc pcx+1
        sta lx0+1
        lda #PAL_FIRST + HUE_GREEN * 16 + 6
        jmp plot
@no:    rts

; ============================================================================
; In flight: the jump
; ============================================================================
hyper_logic:
        lda btn2_new            ; L1 / H
        and #4
        beq @count
        lda hyp_t
        beq @try
        lda #0                  ; (counting: stop)
        sta hyp_t
        lda #<t_jstop
        ldx #>t_jstop
        jmp message
@try:   lda dest
        cmp cursys
        bne :+
        lda #<t_nocourse
        ldx #>t_nocourse
        jmp message
:       lda fuel
        cmp dest_d
        bcs :+
        lda #<t_nofuel
        ldx #>t_nofuel
        jmp message
:       jsr mass_lock
        bcc :+
        lda #<t_blocked
        ldx #>t_blocked
        jmp message
:       lda #HYP_FRAMES
        sta hyp_t
        jmp @msg
@count: lda hyp_t
        beq @r
        jsr secs
        sta tmp4
        lda hyp_t
        sec
        sbc dt
        bcs :+
        lda #0
:       sta hyp_t
        bne :+
        jmp start_hyper
:       jsr secs
        cmp tmp4
        beq @r
@msg:   lda hyp_t
        jsr secs
        ora #'0'
        sta t_jump_n
        lda #<t_jump
        ldx #>t_jump
        jmp message
@r:     rts
; A frames -> whole seconds, rounded up
secs:   ldx #0
:       cmp #1
        bcc :+
        inx
        sbc #60
        bcs :-
:       txa
        rts

; C = 1 if the station or a pirate is within 2048 units on every axis
mass_lock:
        ldx #0
@o:     lda O_TYPE,x
        cmp #T_STATION
        beq @c
        cmp #T_PIRATE
        bne @n
@c:
.macro NEAR_AXIS mid, top
        lda OBJW + (mid - W) * MAXOBJ,x
        clc
        adc #LOCK_UNITS
        cmp #LOCK_UNITS * 2
        bcs @n
        lda OBJW + (mid - W) * MAXOBJ,x
        asl                     ; its sign -> C; the top byte must be all sign
        lda #0
        adc #$FF
        eor #$FF
        cmp OBJW + (top - W) * MAXOBJ,x
        bne @n
.endmacro
        NEAR_AXIS wx + 1, wx + 2
        NEAR_AXIS wy + 1, wy + 2
        NEAR_AXIS wz + 1, wz + 2
        sec
        rts
@n:     inx
        cpx #MAXOBJ
        bne @o
        clc
        rts

start_hyper:
        lda #S_HYPER
        sta state
        lda #110
        sta stimer
        jsr tube_start
        lda #<t_hyper
        ldx #>t_hyper
        jmp message

; out of the tube in the new system
arrive: lda dest
        sta cursys
        lda fuel
        sec
        sbc dest_d
        sta fuel
        lda #0
        sta dest_d
        jsr enter_system
        lda #<t_arrived
        ldx #>t_arrived
        ldy cursys
        jmp message_sys

; ---- A system: its station ahead, its planet beyond, dust; flying in at 8 --------
enter_system:
        lda cursys
        sta dest                ; (no course)
        lda #0
        sta sys_wv
        sta nlive
        sta hyp_t
        sta autodock
        jsr clear_world
        lda #0                  ; the station, ahead and a little to the right
        sta obj
        tax
        lda #T_STATION
        sta O_TYPE,x
        lda #SH_STATION
        sta O_SHAPE,x
        lda #0
        sta O_SPD,x
        lda #255
        sta O_HP,x
        jsr facing_us
        ldx #wxf
        ldy #0
        lda #0
        jsr st_place
        ldx #wyf
        ldy #1
        lda #0
        jsr st_place
        ldx #wzf
        ldy #2
        lda #0
        jsr st_place
        jsr store_w
        lda #1                  ; the planet: the station's place + this system's offset x 256
        sta obj
        tax
        lda #T_PLANET
        sta O_TYPE,x
        lda #0
        sta O_SHAPE,x
        sta O_SPD,x
        jsr facing_us
        ldx cursys
        lda SYS_PX,x
        ldx #wxf
        ldy #0
        jsr st_place
        ldx cursys
        lda SYS_PY,x
        ldx #wyf
        ldy #1
        jsr st_place
        ldx cursys
        lda SYS_PZ,x
        ldx #wzf
        ldy #2
        jsr st_place
        jsr store_w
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
        lda #0
        sta newton
        ldx #8
:       sta vel,x               ; (vel, frac)
        dex
        bpl :-
        lda #$08                ; 8 units a frame to start with
        sta thr+1
        sta vel+5
        lda #0
        sta thr
        jsr set_light
        lda #S_PLAY
        sta state
        lda #60
        sta stimer
        jsr cockpit_static
        jmp sfx_engine_on

; the coordinate at zero page X (its fraction, then 24 bits) = base Y (signed 16)
; + A x 256 (signed)
st_place:
        sta gm_tmp
        lda #0
        sta 0,x                 ; (the fraction)
        lda place_bl,y
        sta 1,x
        lda place_bh,y
        clc
        adc gm_tmp
        sta 2,x
        php
        lda place_bh,y
        jsr sext
        sta tmp3
        lda gm_tmp
        jsr sext
        plp
        adc tmp3
        sta 3,x
        rts
; bases: the station as we come in (0..2); the planet's after a launch (3..5)
place_bl: .byte <600, <-250, <4500, 0, 0, <-420
place_bh: .byte >600, >-250, >4500, 0, 0, >-420

; after a launch the station is behind us, turned round: the planet (its offset
; x and z the other way) is behind it too
planet_launch:
        lda #1
        sta obj
        tax
        lda #T_PLANET
        sta O_TYPE,x
        lda #0
        sta O_SHAPE,x
        sta O_SPD,x
        jsr facing_us
        ldx cursys
        lda SYS_PX,x
        eor #$FF
        clc
        adc #1
        ldx #wxf
        ldy #3
        jsr st_place
        ldx cursys
        lda SYS_PY,x
        ldx #wyf
        ldy #4
        jsr st_place
        ldx cursys
        lda SYS_PZ,x
        eor #$FF
        clc
        adc #1
        ldx #wzf
        ldy #5
        jsr st_place
        jmp store_w

; ---- Pirates: how many and how often depends on the system's security -------------
wave_due:
        ldx cursys
        ldy SYS_SEC,x
        lda sys_wv              ; the first wave after coming in always comes (unless secure)
        bne :+
        cpy #4
        bne @go
:       jsr rnd
        and #3
        cmp SEC_CHANCE,y
        bcc @go
        lda #150                ; not this time
        sta stimer
        rts
@go:    inc sys_wv
        jmp spawn_wave

; the planet, every frame: flying into it is the end (nearer than 1.5 x its radius)
planet_logic:
        lda state
        cmp #S_PLAY
        bne @r
        ldx cursys
        lda SYS_PR,x
        lsr
        clc
        adc SYS_PR,x
        sta tmp3                ; 1.5 r (x 256 units)
        lda #MATH_MUL | MATH_ACC
        sta MATH_MODE
        ldx #wx + 1
        jsr @axis
        bcs @far
        ldx #wy + 1
        jsr @axis
        bcs @far
        ldx #wz + 1
        jsr @axis
        bcs @far
        lda MATH_R0             ; the sum of the squares < (1.5 r)^2 ?
        sta u16
        lda MATH_R1
        sta u16+1
        lda #MATH_MUL
        sta MATH_MODE
        lda tmp3
        sta MATH_A_LO
        sta MATH_B_LO
        lda #0
        sta MATH_A_HI
        sta MATH_B_HI
        lda u16
        cmp MATH_R0
        lda u16+1
        sbc MATH_R1
        bcs @far
        lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        jsr die
        lda #<t_impact
        ldx #>t_impact
        jmp message
@far:   lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
@r:     rts
; |the place / 256| on one axis (zero page X: its middle and top bytes) < 1.5 r? C = 1: no.
; If so, its square goes into the math unit's sum.
@axis:  jsr abs16
        cpx #0
        bne @no
        cmp tmp3
        bcs @no
        sta MATH_A_LO
        sta MATH_B_LO
        lda #0
        sta MATH_A_HI
        sta MATH_B_HI           ; go: added
        clc
        rts
@no:    sec
        rts

; ============================================================================
; Drawing the planet (the object loaded in W)
; ============================================================================
dp_rts: rts
draw_planet:
        lda wz+2
        bmi dp_rts              ; behind us
        lda wx+1                ; the place / 256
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
        bne :+
        lda pkz
        cmp #8
        bcc dp_rts
:       ldx cursys
        lda SYS_HUE,x
        sta pcol
        ldx #pkx                ; the middle
        jsr persp
        clc
        lda u16
        adc #160
        sta pcx
        lda u16+1
        adc #0
        sta pcx+1
        ldx #pky
        jsr persp
        sec
        lda #88
        sbc u16
        sta pcy
        lda #0
        sbc u16+1
        sta pcy+1
        ldx cursys              ; the radius: r x 160 / z
        lda SYS_PR,x
        sta v16
        lda #0
        sta v16+1
        ldx #v16
        jsr persp
        lda u16+1
        beq :+
        lda #255
        sta u16
:       lda u16
        cmp #2
        bcs :+
        jsr proj_pk             ; (a dot, far away)
        bcs @r
        lda pcol
        ora #11
        jmp plot
:       sta prad
        ; off the picture? (cx + r < 0, cx - r > 319, cy + r < 0, cy - r > 175)
        clc
        lda pcx
        adc prad
        lda pcx+1
        adc #0
        bmi @r
        clc
        lda pcy
        adc prad
        sta u16
        lda pcy+1
        adc #0
        bmi @r
        sta u16+1
        sec                     ; the rows: from max(cy - r, 0) ...
        lda pcy
        sbc prad
        tax
        lda pcy+1
        sbc #0
        bmi @t0
        bne @r                  ; (below the picture)
        cpx #VIEW_H
        bcs @r
        stx prt
        jmp :+
@t0:    lda #0
        sta prt
:       lda u16+1               ; ... to min(cy + r, 175)
        bne @b175
        lda u16
        cmp #VIEW_H
        bcc :+
@b175:  lda #VIEW_H - 1
:       sta prb
        jmp pl_draw
@r:
pd_rts: rts

pl_draw:
        ; the right edge: cx - r > 319?
        sec
        lda pcx
        sbc prad
        tax
        lda pcx+1
        sbc #0
        bmi :+
        beq :+
        cmp #1
        bne pd_rts
        cpx #64
        bcs pd_rts
:       jsr blt_wait            ; (both sets of tables free)
        jsr pl_widths
        jsr pl_light
        jsr pl_rows
        ; the jobs: the dark disc (set 0), then the lit part (set 1); by bands
        lda #0
        sta pjob
@jobs:  ldx #1                  ; a band: r / 4 rows (banded), or all of it
        stx pband+1
        lda prad
        ldy cursys
        ldx SYS_BANDS,y
        beq :+
        lsr
        lsr
        bne :+
        lda #1
:       sta pband
        lda SYS_BANDS,y
        beq :+
        lda #0
        sta pband+1
:       sec                     ; the first band starts at cy - r
        lda pcy
        sbc prad
        sta pbs
        lda pcy+1
        sbc #0
        sta pbs+1
        lda #0
        sta tmp4                ; (the band's number: odd ones a shade darker)
@band:  ; rows max(pbs, prt) .. min(pbs + pband - 1, prb)
        lda pbs+1
        bmi @top
        beq :+
        jmp @done
:       lda pbs
        cmp prt
        bcs :+
@top:   lda prt
:       sta rtop
        clc
        lda pbs
        adc pband
        sta u16
        lda pbs+1
        adc pband+1
        sta u16+1
        lda u16
        bne :+
        dec u16+1
:       dec u16                 ; (the last row of the band)
        lda u16+1
        bmi @next
        bne @bot
        lda u16
        cmp prb
        bcc :+
@bot:   lda prb
:       sta rbot
        cmp rtop
        bcc @next
        lda pjob                ; its color
        bne @lit
        lda tmp4
        and #1
        eor #3                  ; dark: shades 3 and 2
        ldx #>XLL
        bne @go
@lit:   lda tmp4
        and #1
        asl
        eor #12                 ; lit: shades 12 and 10
        ldx #>XLL2
@go:    ora pcol
        sta fcol
        jsr spans_go
@next:  inc tmp4
        clc
        lda pbs
        adc pband
        sta pbs
        lda pbs+1
        adc pband+1
        sta pbs+1
        bmi @more
        bne @done
        lda pbs
        cmp prb
        beq @more
        bcs @done
@more:  jmp @band
@done:  inc pjob
        lda pjob
        cmp #2
        bcs :+
        jmp @jobs
:       jmp blt_wait            ; (the tables free again for the ships)

; the half widths: wtab[d] = the biggest x with x^2 + d^2 <= r^2, d = 0..r
pl_widths:
        lda prad
        sta tmp                 ; x
        lda #0
        sta tmp2                ; d
        sta t32                 ; f = x^2 + d^2 - r^2 (16 bits, signed)
        sta t32+1
@d:     lda t32+1               ; while f > 0: f -= 2x - 1, x--
        bmi @ok
        ora t32
        beq @ok
        lda tmp
        asl
        sta w16
        lda #0
        rol
        sta w16+1
        sec
        lda t32
        sbc w16
        sta t32
        lda t32+1
        sbc w16+1
        sta t32+1
        inc t32
        bne :+
        inc t32+1
:       dec tmp
        jmp @d
@ok:    ldy tmp2
        lda tmp
        sta wtab,y
        cpy prad
        beq @r
        tya                     ; f += 2d + 1
        asl
        sta w16
        lda #0
        rol
        sta w16+1
        sec
        lda t32
        adc w16
        sta t32
        lda t32+1
        adc w16+1
        sta t32+1
        inc tmp2
        jmp @d
@r:     rts

; the lit disc's offset: s = r x (1 + light.z) towards the light's (x, -y) on the picture
pl_light:
        lda lightv+4            ; q = (light.z + 16384) / 128: 0..256
        clc
        adc #<16384
        sta u16
        lda lightv+5
        adc #>16384
        sta u16+1
        ldx #7
:       lsr u16+1
        ror u16
        dex
        bne :-
        lda #MATH_MUL
        sta MATH_MODE
        lda prad
        sta MATH_A_LO
        lda #0
        sta MATH_A_HI
        lda u16
        sta MATH_B_LO
        lda u16+1
        sta MATH_B_HI           ; go
        lda MATH_R0             ; s = r x q / 128
        asl
        lda MATH_R1
        rol
        sta v16
        lda MATH_R2
        rol
        sta v16+1
        ; h = max(|x|, |y|) + min / 2: the light's length on the picture, near enough
        ldx #lightv
        jsr abs16
        sta u16
        stx u16+1
        ldx #lightv + 2
        jsr abs16
        sta w16
        stx w16+1
        lda u16                 ; u16 the bigger, w16 the smaller
        cmp w16
        lda u16+1
        sbc w16+1
        bcs :+
        ldx u16
        lda w16
        sta u16
        stx w16
        ldx u16+1
        lda w16+1
        sta u16+1
        stx w16+1
:       lsr w16+1
        ror w16
        clc
        lda u16
        adc w16
        sta w16
        lda u16+1
        adc w16+1
        sta w16+1
        cmp #2                  ; (h < 512: straight at us or away: any way across)
        bcs :+
        lda v16
        sta pox
        lda v16+1
        sta pox+1
        lda #0
        sta poy
        sta poy+1
        jmp @r
:       ldx #lightv             ; ox = s x light.x / h
        jsr @div
        sta pox
        stx pox+1
        ldx #lightv + 2         ; oy = -s x light.y / h
        jsr @div
        sta u16
        sec
        lda #0
        sbc u16
        sta poy
        txa
        sta u16
        lda #0
        sbc u16
        sta poy+1
@r:     lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        rts
; A:X = s (v16) x (the number at zero page X) / h (w16), signed
@div:   lda #MATH_MUL | MATH_SIGNED
        sta MATH_MODE
        lda 0,x
        sta MATH_A_LO
        lda 1,x
        sta MATH_A_HI
        lda v16
        sta MATH_B_LO
        lda v16+1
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
        ldx MATH_R1
        rts

; every row of the planet: the disc's span into set 0, the lit part's into set 1
pl_rows:
        ldy prt
@row:   sty tmp2
        sec                     ; d = row - cy; w = wtab[|d|]
        tya
        sbc pcy
        sta u16
        lda #0
        sbc pcy+1
        sta u16+1
        ldx #u16
        jsr abs16
        tax
        lda wtab,x
        sta tmp                 ; w
        sec                     ; the disc: cx - w .. cx + w -> v16, w16
        lda pcx
        sbc tmp
        sta v16
        lda pcx+1
        sbc #0
        sta v16+1
        clc
        lda pcx
        adc tmp
        sta w16
        lda pcx+1
        adc #0
        sta w16+1
        ldy tmp2
        ldx #0
        jsr span_put
        ; the lit disc: its row d - oy; outside it (|d - oy| > r): nothing lit
        sec
        lda u16
        sbc poy
        sta u16
        lda u16+1
        sbc poy+1
        sta u16+1
        ldx #u16
        jsr abs16
        cpx #0
        bne @none
        cmp prad
        beq :+
        bcs @none
:       tax
        lda wtab,x
        sta tmp
        clc                     ; its middle: cx + ox
        lda pcx
        adc pox
        sta t32
        lda pcx+1
        adc pox+1
        sta t32+1
        sec                     ; left = max(the disc's, cx + ox - w2)
        lda t32
        sbc tmp
        tax
        lda t32+1
        sbc #0
        tay
        cpx v16
        sbc v16+1
        bvc :+
        eor #$80
:       bmi :+
        stx v16
        sty v16+1
:       clc                     ; right = min(the disc's, cx + ox + w2)
        lda t32
        adc tmp
        tax
        lda t32+1
        adc #0
        tay
        cpx w16
        sbc w16+1
        bvc :+
        eor #$80
:       bpl :+
        stx w16
        sty w16+1
:       ldy tmp2
        ldx #4
        jsr span_put
        jmp @nx
@none:  ldy tmp2
        lda #1                  ; (an empty row: right < left)
        sta XLL2,y
        lda #0
        sta XLL2 + $100,y
        sta XLL2 + $200,y
        sta XLL2 + $300,y
@nx:    ldy tmp2
        cpy prb
        beq @r
        iny
        jmp @row
@r:     rts

; row Y of table set X/4 (0 or 1): from v16 to w16 (signed), held inside the picture
span_put:
        lda w16+1               ; right < 0 or left > 319: empty
        bmi @empty
        lda v16+1
        bmi @l0
        beq @lok
        cmp #1
        bne @empty
        lda v16
        cmp #64
        bcs @empty
        bcc @lok
@l0:    lda #0
        sta v16
        sta v16+1
@lok:   lda w16+1
        beq @rok
        cmp #1
        bne @r319
        lda w16
        cmp #64
        bcc @rok
@r319:  lda #<319
        sta w16
        lda #>319
        sta w16+1
@rok:   txa
        bne @s1
        lda v16
        sta XLL,y
        lda v16+1
        sta XLL + $100,y
        lda w16
        sta XLL + $200,y
        lda w16+1
        sta XLL + $300,y
        rts
@s1:    lda v16
        sta XLL2,y
        lda v16+1
        sta XLL2 + $100,y
        lda w16
        sta XLL2 + $200,y
        lda w16+1
        sta XLL2 + $300,y
        rts
@empty: lda #1
        sta v16
        lda #0
        sta v16+1
        sta w16
        sta w16+1
        jmp @rok

; ============================================================================
; Messages and words
; ============================================================================
; "<text><system Y's name>"
message_sys:
        sta ptr
        stx ptr+1
        lda SYS_NL,y
        sta ptr2
        lda SYS_NH,y
        sta ptr2+1
        ldx #0
        ldy #0
:       lda (ptr),y
        beq :+
        sta msgbuf,x
        inx
        iny
        bne :-
:       ldy #0
:       lda (ptr2),y
        sta msgbuf,x
        beq :+
        inx
        iny
        bne :-
:       lda #<msgbuf
        ldx #>msgbuf
        jmp message

t_here:     .byte "YOU ARE HERE: CHOOSE ANOTHER", 0
t_course:   .byte "COURSE: ", 0
t_toofar:   .byte "TOO FAR: 7.0 LIGHT YEARS AT MOST", 0
t_tankfull: .byte "THE TANK IS FULL", 0
t_fuel:     .byte "FUEL ", 0
t_lyhelp:   .byte " LY    CROSS/SPACE: SET COURSE", 0
t_ly:       .byte " LY", 0
t_youhere:  .byte "(YOU ARE HERE)", 0
t_nocourse: .byte "NO COURSE SET (THE STATION'S CHART)", 0
t_jstop:    .byte "JUMP CANCELLED", 0
t_nofuel:   .byte "NOT ENOUGH FUEL", 0
t_blocked:  .byte "TOO CLOSE TO A SHIP OR STATION", 0
t_jump:     .byte "HYPERSPACE JUMP IN "
t_jump_n:   .byte "3", 0
t_hyper:    .byte "HYPERSPACE", 0
t_arrived:  .byte "ARRIVED: ", 0
t_impact:   .byte "YOU FLEW INTO THE PLANET", 0
t_station:  .byte " STATION", 0
t_tfull:    .byte "FULL", 0

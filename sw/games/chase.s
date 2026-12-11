; ============================================================================
; Mirage 64 — CIRCUIT CHASE, a maze chase (sw/games/chase.s)
; ============================================================================
; Our own game in the maze-chase genre (Day 9): BLIP, a spark, runs the traces
; of a circuit board eating energy dots. Four GLITCHES hunt it, each its own way:
;
;   CRASH (red)     straight at BLIP
;   LAG (pink)      at where BLIP will be: 4 cells ahead of it
;   LOOP (cyan)     at BLIP from afar; close up it loses its nerve and runs home
;   STUCK (orange)  at BLIP's mirror image across the board (it's confused)
;
; Now and then they all "scatter" to their corners for a while. The four DEBUG
; CHIPS turn them green and harmless for a few seconds: catch them then, and
; their eyes run home to be fixed. Clear every dot: the next board, faster.
;
;     RUN "GAMES/CHASE"
;     arrows / WASD / D-pad: steer      ENTER / SPACE / START: play, pause
;     ESC / SELECT (on the title): back to BASIC     (Page Up: RESTORE)
;
; How it's made:
;   - LAYER 0: the board, 8 x 8 tiles (sw/tools/make_chase_data.py), 4 bits a
;     pixel at 320 x 240; an eaten dot = its map entry set to the empty tile
;   - LAYER 1: the text (40 columns): the score, messages
;   - SPRITES 0..4: BLIP and the glitches, 16 x 16, four colors each through
;     the sprites' palette offsets (green when debugged, white when it ends)
;   - VSYNC INTERRUPT: the game's beat (60 per second) and the sound
;   - SAMPLED SPEECH (Day 9): if CHASE/READY.SMP and CHASE/OVER.SMP are on the
;     card (sw/tools/wav2smp.py), BLIP talks: timer 2's NMI plays them
;
; Movement: positions in pixels on the maze (a cell = 8). An actor turns only
; at a cell's centre (both coordinates multiples of 8). A glitch never turns
; back: at each centre it takes the way that brings it nearest its target
; (the classic way of the genre: simple rules, lively chases).
;
; It takes over the whole machine: it loads at $1000 and leaves through BASIC's
; cold start.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Video memory --------------------------------------------------------------
MAP      = $4000                ; layer 0's map ($04000), 64 x 32 entries of 2 bytes
TILES    = $8000                ; its tiles ($08000)
VIMG     = $12000               ; the sprites' images
.define IMG(lbl) .lobyte((VIMG + (lbl - sprite_data)) >> 5)
IMGHI    = (VIMG >> 13) & 15
MX0      = 6                    ; the maze's place on the 40 x 30 screen (in cells)
MY0      = 4
SX0      = MX0 * 8 - 4          ; a sprite's X = SX0 + the actor's X (16 x 16, centred on the cell)
SY0      = MY0 * 8 - 4

; ---- Actors: 0 BLIP, 1..4 the glitches -----------------------------------------
NA       = 5
DIR_R    = 0
DIR_L    = 1
DIR_D    = 2
DIR_U    = 3
G_HOME   = 0                    ; a glitch's modes: waiting at home
G_LEAVE  = 1                    ; on its way out through the gate
G_ACTIVE = 2                    ; hunting (or scattering)
G_DEBUG  = 3                    ; green: harmless, slow, aimless
G_EYES   = 4                    ; caught: its eyes run home
EXIT_X   = 13                   ; the cell outside the gate
EXIT_Y   = 7
INSIDE_Y = 9                    ; the home's top row (the eyes' goal)

; ---- States -----------------------------------------------------------------------
S_TITLE  = 0
S_READY  = 1
S_PLAY   = 2
S_DYING  = 3
S_CLEAR  = 4
S_OVER   = 5

; ---- Zero page (BASIC's: free, BASIC isn't running) -------------------------------
state    = $10
frame_go = $11                  ; set by the VSYNC interrupt
fcount   = $12
timer    = $13                  ; (2) the current state's countdown
pad      = $15                  ; the steering: bit per direction (R L D U = bits 0..3), 4 START, 5 QUIT
padold   = $16
padnew   = $17
want     = $18                  ; BLIP's wished-for direction ($FF: none)
lives    = $19
level    = $1A
score    = $1B                  ; (3) BCD, lowest byte first
hiscore  = $1E                  ; (3)
dots     = $21                  ; (2) dots left
fright   = $23                  ; (2) frames of green left
eatpts   = $25                  ; points for the next glitch caught (hundreds, BCD: 2, 4, 8, 16)
phase    = $26                  ; scatter/chase: which step of the schedule
phase_t  = $27                  ; (2) its frames left
scatter  = $29                  ; 1: scattering
seed     = $2A                  ; (2)
ptr      = $2C                  ; (2)
ptr2     = $2E                  ; (2)
tmp      = $30
tmp2     = $31
cx       = $32                  ; a cell (and the next one)
cy       = $33
tx       = $34                  ; a glitch's target cell (signed)
ty       = $35
best     = $36                  ; (2) the nearest distance so far
bestd    = $38
act      = $39                  ; the actor being worked on
hud_dirty = $3A
extra    = $3B                  ; 1: the extra life (10,000) was given
paused   = $3C
spk_ready = $3D                 ; speech: 1 = READY.SMP loaded (bank 40), 2 = OVER.SMP too (bank 48)
spk_over = $3E
dist     = $63                  ; (2) (after the actors' tables)

ax       = $40                  ; (NA) x in pixels on the maze (0..215)
ay       = $45                  ; (NA) y (0..183)
adir     = $4A                  ; (NA) direction
acc      = $4F                  ; (NA) the speed's fraction (16ths of a pixel)
amode    = $54                  ; (NA) a glitch's mode
arel     = $59                  ; (NA) frames until it leaves home
amove    = $5E                  ; (NA) BLIP: 1 = moving

; ---- RAM ------------------------------------------------------------------------------
attr     = $0500                ; (NA x 8) the sprites' attributes, written to $1F800 every picture
maze     = $0600                ; (MAZE_W x MAZE_H) the cells, as play changes them
pal_save = $0A00                ; (512) the whole palette as it was

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  sei
        cld
        lda CINV
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda NMINV
        sta old_nmi
        lda NMINV+1
        sta old_nmi+1
        cli
        lda SPEED
        sta old_speed
        lda #3                  ; 25 MHz
        sta SPEED
        jsr save_palette
        jsr set_palette
        jsr upload
        jsr text_setup
        jsr sound_setup
        jsr load_speech         ; (before our interrupts: the card's DOS needs the kernel)
        lda #$A5
        sta seed
        lda #$3C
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
        lda #1
        sta level
        jsr layers_on
        jsr irq_on
        jmp title

; ============================================================================
; The states
; ============================================================================
title:  lda #S_TITLE
        sta state
        jsr sprites_off
        jsr clear_text
        lda #LM_OFF             ; the title on black: the board's layer off
        sta VID_L0+LR_CONFIG
        jsr hud
        ldx #<t_title
        ldy #>t_title
        lda #MY0 + 9
        jsr print_center
        ldx #<t_cast
        ldy #>t_cast
        lda #MY0 + 12
        jsr print_center
        ldx #<t_press
        ldy #>t_press
        lda #MY0 + 15
        jsr print_center
        ldx #<t_keys
        ldy #>t_keys
        lda #MY0 + 17
        jsr print_center
@loop:  jsr wait_frame
        jsr read_input
        lda padnew
        and #$10                ; START
        bne new_game
        lda padnew
        and #$20                ; QUIT
        beq @loop
        jmp leave

new_game:
        lda #0
        sta score
        sta score+1
        sta score+2
        sta extra
        lda #3
        sta lives
        lda #1
        sta level
        jsr clear_text
        jsr new_board
        lda #LM_TILES | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG    ; the board's layer on
        ; fall into a new life

new_life:
        jsr place_actors
        jsr hud
        lda #S_READY
        sta state
        ldx #<t_ready
        ldy #>t_ready
        lda #MY0 + 12
        jsr print_center
        jsr sprites_out
        lda spk_ready           ; "READY!" spoken, if it's on the card
        beq @nos
        lda #40
        jsr say
@nos:   jsr start_jingle
        lda #130
        sta timer
@wait:  jsr wait_frame
        jsr read_input
        lda padnew
        and #$20
        beq @w2
        jmp title
@w2:    dec timer
        bne @wait
        lda #MY0 + 12
        jsr clear_msg
        lda #S_PLAY
        sta state

play:   jsr wait_frame
        jsr read_input
        lda padnew
        and #$20                ; ESC / SELECT: back to the title
        beq @np
        jmp title
@np:    lda padnew
        and #$10                ; START: pause
        beq @go
        jsr pause
@go:    jsr move_blip
        jsr eat
        lda state
        cmp #S_PLAY
        bne @after
        jsr glitches
        jsr meet
        jsr timers
@after: jsr sprites_out
        lda hud_dirty
        beq @nohud
        jsr hud
@nohud: lda state
        cmp #S_PLAY
        beq play
        cmp #S_DYING
        beq dying
        ; ---- the board is clear: the walls flash, then the next one, faster ---------
        jsr sound_quiet
        lda #120
        sta timer
@flash: jsr wait_frame
        lda timer
        and #8
        jsr wall_color
        dec timer
        bne @flash
        lda #0
        jsr wall_color
        inc level
        jsr new_board
        jmp new_life

dying:  jsr sound_quiet
        jsr sfx_death
        lda #90
        sta timer
@d:     jsr wait_frame
        jsr sprites_out
        dec timer
        bne @d
        dec lives
        lda #1
        sta hud_dirty
        jsr hud
        lda lives
        beq game_over
        jmp new_life

game_over:
        lda #S_OVER
        sta state
        ldx #<t_over
        ldy #>t_over
        lda #MY0 + 12
        jsr print_center
        jsr sprites_off
        lda spk_over
        beq @nos
        lda #48
        jsr say
@nos:   lda #200
        sta timer
@o:     jsr wait_frame
        dec timer
        bne @o
        jmp title

pause:  ldx #<t_paused
        ldy #>t_paused
        lda #MY0 + 12
        jsr print_center
        jsr sound_quiet
@p:     jsr wait_frame
        jsr read_input
        lda padnew
        and #$10
        beq @p
        lda #MY0 + 12
        jmp clear_msg

; ---- Back to BASIC -------------------------------------------------------------------
leave:  sei
        lda #$7F                ; timer 2 (speech) off
        sta CIA2_ICR
        lda #0
        sta CIA2_CRA
        sta VID_IEN
        lda #$FF
        sta VID_ISR
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        lda old_nmi
        sta NMINV
        lda old_nmi+1
        sta NMINV+1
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
@keys:  lda KBD_STATUS          ; the keys pressed while playing: not for BASIC
        bpl @kdone
        sta KBD_EVENT
        jmp @keys
@kdone: lda old_speed
        sta SPEED
        lda #FF                 ; clear the screen
        jsr K_CHROUT
        jmp BASIC_COLD          ; (we used BASIC's program area: start fresh)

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

; The steering: pads, arrows, WASD -> pad: bit 0 R, 1 L, 2 D, 3 U, 4 START, 5 QUIT
read_input:
        lda pad
        sta padold
        lda #0
        sta tmp
        lda PAD1
        ora PAD2
        sta tmp2
        and #$20                ; RIGHT
        beq @1
        lda #1
        ora tmp
        sta tmp
@1:     lda tmp2
        and #$80                ; LEFT
        beq @2
        lda #2
        ora tmp
        sta tmp
@2:     lda tmp2
        and #$40                ; DOWN
        beq @3
        lda #4
        ora tmp
        sta tmp
@3:     lda tmp2
        and #$10                ; UP
        beq @4
        lda #8
        ora tmp
        sta tmp
@4:     lda tmp2
        and #$08                ; START
        beq @5
        lda #$10
        ora tmp
        sta tmp
@5:     lda tmp2
        and #$01                ; SELECT
        beq @6
        lda #$20
        ora tmp
        sta tmp
@6:     lda PAD1H               ; CROSS: START too
        ora PAD2H
        and #$40
        beq @7
        lda #$10
        ora tmp
        sta tmp
@7:     ldx #KEYN - 1           ; the keyboard: which of our keys are held
@k:     ldy key_byte,x
        lda KBD_KEYS,y
        and key_bit,x
        beq @kn
        lda key_pad,x
        ora tmp
        sta tmp
@kn:    dex
        bpl @k
        lda tmp
        sta pad
        eor padold
        and pad
        sta padnew
@drain: lda KBD_STATUS          ; (the key events themselves: not needed, thrown away)
        bpl @r
        sta KBD_EVENT
        jmp @drain
@r:     rts
; arrows, WASD, Enter, Space, Esc (USB key numbers: byte = n / 8, bit = n % 8)
KEYN = 11
key_byte: .byte $4F/8, $50/8, $51/8, $52/8, $07/8, $04/8, $16/8, $1A/8, $28/8, $2C/8, $29/8
key_bit:  .byte 1<<($4F&7), 1<<($50&7), 1<<($51&7), 1<<($52&7), 1<<($07&7), 1<<($04&7), 1<<($16&7), 1<<($1A&7), 1<<($28&7), 1<<($2C&7), 1<<($29&7)
key_pad:  .byte 1, 2, 4, 8, 1, 2, 4, 8, $10, $10, $20

; ============================================================================
; The board
; ============================================================================
; A new board: the cells from maze_init, the map from maze_tiles, every dot back
new_board:
        ldx #0
@c:     lda maze_init,x                 ; (MAZE_W x MAZE_H = 621 bytes: three runs)
        sta maze,x
        lda maze_init+256,x
        sta maze+256,x
        inx
        bne @c
@c2:    lda maze_init+512,x
        sta maze+512,x
        inx
        cpx #<(MAZE_W * MAZE_H - 512)
        bne @c2
        lda #<NDOTS
        sta dots
        lda #>NDOTS
        sta dots+1
        lda #0                          ; the map: every row of the maze
        sta cy
@row:   lda #0
        sta cx
        jsr map_at                      ; port 0 at (0, cy)
        ldx cy
        lda row_lo,x
        clc
        adc #<maze_tiles
        sta ptr
        lda row_hi,x
        adc #>maze_tiles
        sta ptr+1
        ldy #0
@t:     lda (ptr),y
        sta VID_DATA
        lda #$10                        ; (the tiles' palette offset: 1)
        sta VID_DATA
        iny
        cpy #MAZE_W
        bne @t
        inc cy
        lda cy
        cmp #MAZE_H
        bne @row
        rts

; Port 0 at the map entry of cell (cx, cy)
map_at: lda cy
        clc
        adc #MY0
        lsr                             ; row x 128 = (row / 2) x 256 + (row & 1) x 128
        sta tmp
        lda #0
        ror
        sta tmp2
        lda cx
        clc
        adc #MX0
        asl
        ora tmp2
        sta VID_ADDR_L
        lda tmp
        clc
        adc #>MAP
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        rts

; A = the cell at (cx, cy) -> A (cx may be -1 or MAZE_W: the tunnel wraps)
cell:   ldx cx
        bpl @a
        ldx #MAZE_W - 1
@a:     cpx #MAZE_W
        bcc @b
        ldx #0
@b:     stx tmp
        ldy cy
        cpy #MAZE_H
        bcs @wall
        lda row_lo,y
        clc
        adc tmp
        sta ptr
        lda row_hi,y
        adc #>maze
        sta ptr+1
        ldy #0
        lda (ptr),y
        rts
@wall:  lda #C_WALL
        rts


; ============================================================================
; The actors
; ============================================================================
place_actors:
        lda #START_X * 8                ; BLIP
        sta ax
        lda #START_Y * 8
        sta ay
        lda #DIR_L
        sta adir
        lda #$FF
        sta want
        lda #0
        sta amove
        ldx #4                          ; the glitches: CRASH outside, the others at home
@g:     lda start_x,x
        sta ax,x
        lda start_y,x
        sta ay,x
        lda start_dir,x
        sta adir,x
        lda start_mode,x
        sta amode,x
        lda start_rel,x
        sta arel,x
        lda #0
        sta acc,x
        dex
        bne @g
        lda #0
        sta acc
        sta fright
        sta fright+1
        sta phase
        sta scatter
        jsr next_phase
        rts
start_x:    .byte 0, EXIT_X * 8, 11 * 8, 13 * 8, 15 * 8
start_y:    .byte 0, EXIT_Y * 8, 10 * 8, 10 * 8, 10 * 8
start_dir:  .byte 0, DIR_L, DIR_U, DIR_U, DIR_U
start_mode: .byte 0, G_ACTIVE, G_HOME, G_HOME, G_HOME
start_rel:  .byte 0, 0, 30, 150, 255           ; (frames)

; The scatter/chase schedule (in seconds): scatter 7, chase 20, scatter 7, chase 20,
; scatter 5, then chase for good. Each change: the glitches turn round.
next_phase:
        ldx phase
        lda phase_len,x
        beq @last
        sta tmp                         ; seconds x 60 -> frames
        lda #0
        sta phase_t
        sta phase_t+1
        ldy #60
@m:     clc
        lda phase_t
        adc tmp
        sta phase_t
        bcc @n
        inc phase_t+1
@n:     dey
        bne @m
        txa
        and #1
        eor #1
        sta scatter                     ; even steps scatter
        inc phase
        rts
@last:  lda #0
        sta scatter
        lda #$FF
        sta phase_t
        sta phase_t+1
        rts
phase_len: .byte 7, 20, 7, 20, 5, 0

timers: lda phase_t                     ; scatter/chase
        bne @dec
        lda phase_t+1
        beq @next
        dec phase_t+1
@dec:   dec phase_t
        jmp @fr
@next:  lda phase_t+1
        cmp #$FF
        beq @fr
        jsr next_phase
        jsr turn_round
@fr:    lda fright                      ; the green time
        ora fright+1
        beq @rel
        lda fright
        bne @f1
        dec fright+1
@f1:    dec fright
        lda fright
        ora fright+1
        bne @rel
        ldx #4                          ; over: the green ones hunt again
@g:     lda amode,x
        cmp #G_DEBUG
        bne @gn
        lda #G_ACTIVE
        sta amode,x
@gn:    dex
        bne @g
        jsr sound_quiet
@rel:   ldx #4                          ; leaving home, one by one
@h:     lda amode,x
        cmp #G_HOME
        bne @hn
        lda arel,x
        beq @go
        dec arel,x
        jmp @hn
@go:    lda #G_LEAVE
        sta amode,x
@hn:    dex
        bne @h
        rts

turn_round:
        ldx #4
@t:     lda amode,x
        cmp #G_ACTIVE
        bne @n
        lda adir,x
        eor #1
        sta adir,x
@n:     dex
        bne @t
        rts

; ---- BLIP --------------------------------------------------------------------------
move_blip:
        lda pad                         ; the wish: the latest direction held
        and #$0F
        beq @nowish
        ldx #0
@b:     lsr
        bcs @got
        inx
        bne @b
@got:   stx want
@nowish:
        ldx #0
        stx act
        lda want                        ; a turn back: at once, anywhere
        bmi @steps
        eor #1
        cmp adir
        bne @steps
        lda want
        sta adir
        lda #1
        sta amove
@steps: lda #16                         ; 1 pixel a picture (16 sixteenths)
        jsr step_actor
        rts

; Move actor `act` by A sixteenths of a pixel; at each cell's centre it decides
; (BLIP: its wish or straight on; a glitch: think)
step_actor:
        ldx act
        clc
        adc acc,x
        sta acc,x
@px:    ldx act
        lda acc,x
        cmp #16
        bcs @one
        rts
@one:   sbc #16                         ; (C = 1)
        sta acc,x
        lda ax,x
        ora ay,x
        and #7
        bne @move
        jsr decide                      ; at a centre
        ldx act
        bcs @px                         ; (C = 1: it stays)
@move:  ldy adir,x
        lda ax,x
        clc
        adc dir_dx,y
        cmp #$FF                        ; the tunnel: off the left -> the right, and back
        bne @r
        lda #MAZE_W * 8 - 1
@r:     cmp #MAZE_W * 8
        bne @x
        lda #0
@x:     sta ax,x
        lda ay,x
        clc
        adc dir_dy,y
        sta ay,x
        jmp @px
dir_dx: .byte 1, $FF, 0, 0
dir_dy: .byte 0, 0, 1, $FF

; At a centre: choose the direction. -> C = 1: it doesn't move
decide: ldx act
        lda ax,x
        lsr
        lsr
        lsr
        sta cx
        lda ay,x
        lsr
        lsr
        lsr
        sta cy
        cpx #0
        bne think
        lda want                        ; BLIP: the wish, if it's open
        bmi @straight
        jsr open_for
        bcc @straight
        lda want
        sta adir
        lda #1
        sta amove
        clc
        rts
@straight:
        lda adir
        jsr open_for
        bcc @stop
        lda #1
        sta amove
        clc
        rts
@stop:  lda #0
        sta amove
        sec
        rts

; Is the cell next to (cx, cy) in direction A open for actor `act`? -> C = 1: yes
open_for:
        tay
        lda cx
        pha
        lda cy
        pha
        lda cx
        clc
        adc dir_dx,y
        sta cx
        lda cy
        clc
        adc dir_dy,y
        sta cy
        jsr cell
        tay
        pla
        sta cy
        pla
        sta cx
        cpy #C_WALL
        beq @no
        cpy #C_VOID
        beq @no
        ldx act
        beq @blip
        cpy #C_GATE                     ; a glitch: the gate and home only going out, or home
        beq @inout
        cpy #C_HOME
        bne @yes
@inout: lda amode,x
        cmp #G_LEAVE
        beq @yes
        cmp #G_EYES
        beq @yes
        cmp #G_HOME
        beq @yes
@no:    clc
        rts
@blip:  cpy #C_GATE
        beq @no
        cpy #C_HOME
        beq @no
@yes:   sec
        rts

; A glitch at a centre: its target, then the nearest way (never back, unless it must)
think:  lda amode,x
        cmp #G_HOME
        bne @t1
        sec                             ; waiting: it stays
        rts
@t1:    cmp #G_LEAVE
        bne @t2
        lda cx                          ; out through the gate: arrived?
        cmp #EXIT_X
        bne @tgt_exit
        lda cy
        cmp #EXIT_Y
        bne @tgt_exit
        lda #G_ACTIVE
        sta amode,x
        lda #DIR_L
        sta adir,x
        jmp @t4
@tgt_exit:
        lda #EXIT_X
        sta tx
        lda #EXIT_Y
        sta ty
        jmp choose
@t2:    cmp #G_EYES
        bne @t3
        lda cx                          ; the eyes: home?
        cmp #EXIT_X
        bne @tgt_home
        lda cy
        cmp #INSIDE_Y
        bne @tgt_home
        lda #G_LEAVE                    ; fixed: out again, up through the gate
        sta amode,x
        lda #DIR_U
        sta adir,x
        jmp @tgt_exit
@tgt_home:                              ; the way home: precomputed (make_chase_data.py)
        ldy cy                          ; (the gate and the cell above it: down)
        lda row_lo,y
        clc
        adc cx
        sta ptr
        lda row_hi,y
        adc #0
        sta ptr+1
        clc
        lda ptr
        adc #<home_dir
        sta ptr
        lda ptr+1
        adc #>home_dir
        sta ptr+1
        ldy #0
        lda (ptr),y
        sta adir,x
        clc
        rts
@t3:    cmp #G_DEBUG
        bne @t4
        jsr random                      ; green: any open way but back
        and #3
        sta tx
        ldy #4
@try:   lda tx
        eor #1
        cmp adir,x
        beq @skip
        lda tx
        jsr open_for
        bcc @skip
        ldx act
        lda tx
        sta adir,x
        clc
        rts
@skip:  ldx act
        lda tx
        clc
        adc #1
        and #3
        sta tx
        dey
        bne @try
        jmp choose                      ; (nothing but back: let choose do it)
@t4:    lda scatter                     ; hunting
        bne @corner
        lda kind_jmp_hi-1,x
        pha
        lda kind_jmp_lo-1,x
        pha
        rts
@corner:
        lda corner_x-1,x
        sta tx
        lda corner_y-1,x
        sta ty
        jmp choose
kind_jmp_lo: .byte <(t_crash-1), <(t_lag-1), <(t_loop-1), <(t_stuck-1)
kind_jmp_hi: .byte >(t_crash-1), >(t_lag-1), >(t_loop-1), >(t_stuck-1)
corner_x:   .byte MAZE_W - 2, 1, MAZE_W - 2, 1
corner_y:   .byte $FE, $FE, MAZE_H + 1, MAZE_H + 1

; BLIP's cell -> tx, ty
blip_cell:
        lda ax
        clc
        adc #4
        lsr
        lsr
        lsr
        sta tx
        lda ay
        clc
        adc #4
        lsr
        lsr
        lsr
        sta ty
        rts
t_crash:                                ; straight at BLIP
        jsr blip_cell
        jmp choose
t_lag:  jsr blip_cell                   ; 4 cells ahead of it
        ldy adir
        lda dir_dx,y
        asl
        asl
        clc
        adc tx
        sta tx
        lda dir_dy,y
        asl
        asl
        clc
        adc ty
        sta ty
        jmp choose
t_loop: jsr blip_cell                   ; at BLIP, but close up (within 6 cells): home to its corner
        lda tx
        sec
        sbc cx
        bpl @a
        eor #$FF
        clc
        adc #1
@a:     cmp #6
        bcs choose
        lda ty
        sec
        sbc cy
        bpl @b
        eor #$FF
        clc
        adc #1
@b:     cmp #6
        bcs choose
        ldx act
        lda corner_x-1,x
        sta tx
        lda corner_y-1,x
        sta ty
        jmp choose
t_stuck:                                ; BLIP's mirror image across the board
        jsr blip_cell
        lda #MAZE_W - 1
        sec
        sbc tx
        sta tx
        lda #MAZE_H - 1
        sec
        sbc ty
        sta ty
        ; fall into choose

; The open way (not back) whose next cell is nearest the target (tx, ty) -> adir
choose: lda #$FF
        sta best
        sta best+1
        sta bestd
        ldy #3                          ; in the order U, D, L, R (ties: the first)
@d:     sty tmp2
        ldx act
        tya
        eor #1
        cmp adir,x
        beq @next                       ; never back
        tya
        jsr open_for
        bcc @next
        ldy tmp2
        lda cx                          ; the distance from that cell to the target, squared
        clc
        adc dir_dx,y
        sec
        sbc tx
        jsr square
        sta dist
        stx dist+1
        lda cy
        clc
        ldy tmp2
        adc dir_dy,y
        sec
        sbc ty
        jsr square
        clc
        adc dist
        sta dist
        txa
        adc dist+1
        sta dist+1
        cmp best+1                      ; nearer?
        bcc @take
        bne @next
        lda dist
        cmp best
        bcs @next
@take:  lda dist
        sta best
        lda dist+1
        sta best+1
        lda tmp2
        sta bestd
@next:  ldy tmp2
        dey
        bpl @d
        ldx act
        lda bestd
        bpl @set
        lda adir,x                      ; a dead end: back after all
        eor #1
@set:   sta adir,x
        clc
        rts

; A (signed) squared -> A low, X high (|A| up to 127)
square: bpl @p
        eor #$FF
        clc
        adc #1
@p:     cmp #48
        bcc @t
        lda #47                         ; (far is far: no overflow)
@t:     tax
        lda sq_lo,x
        pha
        lda sq_hi,x
        tax
        pla
        rts
sq_lo:  .repeat 48, i
        .byte <(i * i)
        .endrep
sq_hi:  .repeat 48, i
        .byte >(i * i)
        .endrep

; ---- The glitches, every picture ------------------------------------------------------
glitches:
        ldx #1
@g:     stx act
        lda amode,x                     ; speed: hunting a bit slower than BLIP, faster each board
        cmp #G_EYES
        beq @eyes
        cmp #G_DEBUG
        beq @slow
        lda ay,x                        ; in the tunnel row: slow
        cmp #10 * 8
        bne @norm
        lda ax,x
        cmp #5 * 8
        bcc @slow
        cmp #(MAZE_W - 5) * 8
        bcs @slow
@norm:  lda level
        clc
        adc #13
        cmp #18
        bcc @spd
        lda #18
        bne @spd
@slow:  lda #8
        bne @spd
@eyes:  lda #32
@spd:   jsr step_actor
        ldx act
        inx
        cpx #NA
        bne @g
        rts

; ---- Eating: BLIP at a centre over a dot or a chip ---------------------------------
eat:    lda ax
        ora ay
        and #7
        bne @r
        lda ax
        lsr
        lsr
        lsr
        sta cx
        lda ay
        lsr
        lsr
        lsr
        sta cy
        jsr cell
        cmp #C_DOT
        beq @dot
        cmp #C_POWER
        beq @chip
@r:     rts
@dot:   lda #$10                        ; 10 points (BCD)
        ldx #0
        jsr add_score
        jsr sfx_dot
        jmp @gone
@chip:  lda #$50                        ; 50 points, and green time
        ldx #0
        jsr add_score
        jsr debug_all
@gone:  ldy #0
        lda #C_PATH
        sta (ptr),y                     ; (ptr: the cell, from `cell`)
        jsr map_at
        lda #T_EMPTY
        sta VID_DATA
        lda dots
        bne @d
        dec dots+1
@d:     dec dots
        lda dots
        ora dots+1
        bne @r2
        lda #S_CLEAR
        sta state
@r2:    rts

debug_all:
        lda level                       ; green time: 6 s, a second less each board, at least 2
        asl
        sta tmp
        lda #7
        sec
        sbc level
        bcc @min
        cmp #2
        bcs @ok
@min:   lda #2
@ok:    tax                             ; seconds -> frames
        lda #0
        sta fright
        sta fright+1
@m:     clc
        lda fright
        adc #60
        sta fright
        bcc @n
        inc fright+1
@n:     dex
        bne @m
        lda #$02                        ; the first caught: 200
        sta eatpts
        ldx #4
@g:     lda amode,x
        cmp #G_ACTIVE
        beq @turn
        cmp #G_DEBUG
        bne @nx
@turn:  lda amode,x
        cmp #G_ACTIVE
        bne @keep
        lda adir,x                      ; (they turn round when it starts)
        eor #1
        sta adir,x
@keep:  lda #G_DEBUG
        sta amode,x
@nx:    dex
        bne @g
        jmp sfx_debug

; ---- BLIP meets a glitch -------------------------------------------------------------
meet:   ldx #1
@g:     lda amode,x
        cmp #G_ACTIVE
        beq @near
        cmp #G_DEBUG
        bne @next
@near:  lda ax,x
        sec
        sbc ax
        bcs @a
        eor #$FF
        adc #1
@a:     cmp #6
        bcs @next
        lda ay,x
        sec
        sbc ay
        bcs @b
        eor #$FF
        adc #1
@b:     cmp #6
        bcs @next
        lda amode,x
        cmp #G_DEBUG
        beq @catch
        lda #S_DYING                    ; caught by a glitch
        sta state
        lda #0
        sta timer+1
        rts
@catch: lda #G_EYES                     ; a green one: its eyes go home
        sta amode,x
        lda #0
        sta acc,x
        stx tmp2
        lda eatpts
        ldx #1
        jsr add_score_h
        sed
        lda eatpts                      ; 200, 400, 800, 1600 (BCD)
        clc
        adc eatpts
        sta eatpts
        cld
        jsr sfx_catch
        ldx tmp2
@next:  inx
        cpx #NA
        bne @g
        rts

; ---- The score (BCD) ----------------------------------------------------------------
add_score:                              ; A = points (BCD, up to 99)
        sed
        clc
        adc score
        sta score
        lda score+1
        adc #0
        sta score+1
        lda score+2
        adc #0
        sta score+2
        cld
        jmp scored
add_score_h:                            ; A = hundreds (BCD)
        sed
        clc
        adc score+1
        sta score+1
        lda score+2
        adc #0
        sta score+2
        cld
scored: lda #1
        sta hud_dirty
        lda extra                       ; 10,000: an extra BLIP
        bne @hi
        lda score+2
        bne @life
        lda score+1
        cmp #$10
        bcc @hi
@life:  inc lives
        lda #1
        sta extra
        jsr sfx_extra
@hi:    lda score+2                     ; the high score
        cmp hiscore+2
        bcc @r
        bne @new
        lda score+1
        cmp hiscore+1
        bcc @r
        bne @new
        lda score
        cmp hiscore
        bcc @r
@new:   lda score
        sta hiscore
        lda score+1
        sta hiscore+1
        lda score+2
        sta hiscore+2
@r:     rts

; ============================================================================
; The picture
; ============================================================================
sprites_out:
        ldx #0                          ; X: the attribute's offset
        ldy #0                          ; Y: the actor
@a:     sty act
        lda #<IMGHI                     ; +1: the image's top bits (4 bits a pixel)
        sta attr+1,x
        lda ax,y                        ; +2/+3: X
        clc
        adc #SX0
        sta attr+2,x
        lda #0
        adc #0
        sta attr+3,x
        lda ay,y                        ; +4/+5: Y
        clc
        adc #SY0
        sta attr+4,x
        lda #0
        adc #0
        sta attr+5,x
        lda #SZ_FRONT
        sta attr+6,x
        cpy #0
        bne @glitch
        ; BLIP: its spark turns (or its burst, dying)
        lda state
        cmp #S_DYING
        beq @burst
        lda fcount
        lsr
        lsr
        and #3
        cmp #3
        bne @bf
        lda #1
@bf:    tay
        lda blip_img,y
        sta attr+0,x
        lda #(SS_16 << 6) | (SS_16 << 4) | 4
        sta attr+7,x
        jmp @next
@burst: lda #90                         ; dying: the burst's frames (timer 90 .. 0)
        sec
        sbc timer
        lsr
        lsr
        lsr
        lsr
        cmp #4
        bcc @bf2
        lda #0                          ; (then gone)
        sta attr+6,x
        lda #3
@bf2:   tay
        lda burst_img,y
        sta attr+0,x
        lda #(SS_16 << 6) | (SS_16 << 4) | 4
        sta attr+7,x
        jmp @next
@glitch:
        lda state                       ; dying: the glitches vanish
        cmp #S_DYING
        bne @gv
        lda #0
        sta attr+6,x
@gv:    lda amode,y
        cmp #G_EYES
        bne @body
        lda #IMG(spr_eyes)
        sta attr+0,x
        lda #(SS_16 << 6) | (SS_16 << 4) | 9
        sta attr+7,x
        jmp @next
@body:  lda fcount                      ; legs walking
        and #8
        beq @l0
        lda #IMG(spr_glitch1)
        bne @l1
@l0:    lda #IMG(spr_glitch0)
@l1:    sta attr+0,x
        tya                             ; the color: its own (palette 4 + n), green, or blinking white
        clc
        adc #4
        sta tmp
        lda amode,y
        cmp #G_DEBUG
        bne @col
        lda #9
        sta tmp
        lda fright+1                    ; the last 2 seconds: blinking
        bne @col
        lda fright
        cmp #120
        bcs @col
        and #8
        beq @col
        lda #10
        sta tmp
@col:   lda tmp
        ora #(SS_16 << 6) | (SS_16 << 4)
        sta attr+7,x
@next:  txa
        clc
        adc #8
        tax
        ldy act
        iny
        cpy #NA
        beq @out
        jmp @a
@out:   lda #<VRAM_SPRITES              ; into the chip
        ldx #>VRAM_SPRITES
        ldy #VID_INCR_1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
@w:     lda attr,x
        sta VID_DATA
        inx
        cpx #NA * 8
        bne @w
        rts
blip_img:  .byte IMG(spr_blip0), IMG(spr_blip1), IMG(spr_blip2)
burst_img: .byte IMG(spr_burst0), IMG(spr_burst1), IMG(spr_burst2), IMG(spr_burst3)

sprites_off:
        lda #<VRAM_SPRITES
        ldx #>VRAM_SPRITES
        ldy #VID_INCR_1 | ^VRAM_SPRITES
        jsr port0
        ldx #NA * 8
        lda #0
@z:     sta VID_DATA
        dex
        bne @z
        rts

; The walls' color: A != 0 white (the board is clear), 0 as made
wall_color:
        pha
        lda #(16 + 1) * 2
        jsr pal_point
        pla
        beq @normal
        lda #$FF
        sta VID_DATA
        lda #$0F
        sta VID_DATA
        rts
@normal:
        lda pal_tiles + 2
        sta VID_DATA
        lda pal_tiles + 3
        sta VID_DATA
        rts

; ---- The text ------------------------------------------------------------------------
hud:    lda #0
        sta hud_dirty
        lda #1
        ldx #1
        jsr text_pos
        ldx #<t_score
        ldy #>t_score
        jsr print
        ldx #score
        jsr print_bcd
        lda #1
        ldx #27
        jsr text_pos
        ldx #<t_hi
        ldy #>t_hi
        jsr print
        ldx #hiscore
        jsr print_bcd
        lda #MY0 + MAZE_H + 1
        ldx #1
        jsr text_pos
        ldx #<t_lives
        ldy #>t_lives
        jsr print
        lda lives
        jsr digit
        lda #MY0 + MAZE_H + 1
        ldx #29
        jsr text_pos
        ldx #<t_level
        ldy #>t_level
        jsr print
        lda level
        jsr digit
        lda #0
        ldx #12
        jsr text_pos
        ldx #<t_name
        ldy #>t_name
        jmp print

digit:  cmp #10
        bcc @d
        lda #9
@d:     ora #'0'
        sta VID_DATA
        lda #$07                        ; yellow
        sta VID_DATA
        rts

print_bcd:                              ; the 3 bytes at zero page X, 6 digits
        lda 2,x
        jsr @two
        lda 1,x
        jsr @two
        lda 0,x
@two:   pha
        lsr
        lsr
        lsr
        lsr
        jsr @dig
        pla
        and #$0F
@dig:   ora #'0'
        sta VID_DATA
        lda #$01
        sta VID_DATA
        rts

print:  stx ptr2                        ; the 0-terminated text at Y:X, in color tcol
        sty ptr2+1
        ldy #0
@l:     lda (ptr2),y
        beq @r
        sta VID_DATA
        lda tcol
        sta VID_DATA
        iny
        bne @l
@r:     rts

print_center:                           ; the text at Y:X on row A, in the middle
        sta tmp
        stx ptr2
        sty ptr2+1
        ldy #0
@len:   lda (ptr2),y
        beq @got
        iny
        bne @len
@got:   tya
        lsr
        eor #$FF
        sec
        adc #20
        tax
        dex                             ; (one column of black either side)
        stx msg_x
        tya
        clc
        adc #2
        sta msg_w
        lda tmp
        sta msg_row
        jsr board_hole                  ; the board under it: black, while it shows
        lda msg_row
        ldx msg_x
        inx
        jsr text_pos
        lda #MSGCOL
        sta tcol
        ldx ptr2
        ldy ptr2+1
        jsr print
        lda #$01
        sta tcol
        rts
MSGCOL = $07                            ; yellow

; The board's cells under a message (screen row msg_row, columns msg_x .. + msg_w):
; board_hole: the empty tile; board_back: as the maze is now (eaten dots stay eaten)
board_hole:
        lda #$FF
        bne board_cells
board_back:
        lda #0
board_cells:
        sta bc_flag
        lda msg_row
        sec
        sbc #MY0
        cmp #MAZE_H
        bcs @r                          ; (not on the board)
        sta cy
        lda msg_x
        sec
        sbc #MX0
        sta cx
        lda msg_w
        sta bc_n
@c:
        lda cx
        cmp #MAZE_W
        bcs @n                          ; (off the board)
        jsr cell                        ; -> A, ptr = the cell
        ldx bc_flag
        bne @empty
        cmp #C_DOT
        beq @dot
        cmp #C_POWER
        beq @chip
        cmp #C_WALL
        beq @made
        cmp #C_GATE
        beq @made
        cmp #C_VOID
        beq @made
@empty: lda #T_EMPTY
        bne @put
@dot:   lda #T_DOT
        bne @put
@chip:  lda #T_POWER
        bne @put
@made:  lda ptr                         ; walls: as made (maze_tiles, the same place as the cell)
        sec
        sbc #<maze
        sta ptr2
        lda ptr+1
        sbc #>maze
        sta ptr2+1
        clc
        lda ptr2
        adc #<maze_tiles
        sta ptr2
        lda ptr2+1
        adc #>maze_tiles
        sta ptr2+1
        ldy #0
        lda (ptr2),y
@put:   pha
        jsr map_at
        pla
        sta VID_DATA
@n:     inc cx
        dec bc_n
        bne @c
@r:     rts

clear_msg:                              ; row A: spaces (and the board under the message back)
        pha
        jsr board_back
        pla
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

; Port 0 to text row A, column X (characters: step 1, char then colors)
text_pos:
        sta tmp
        txa
        asl
        ldx tmp
        ldy #VID_INCR_1
        jmp port0

clear_text:                             ; every row of the 128 x 32 map: spaces, white on transparent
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

color_all:                              ; every cell's colors = SCR_COLOR (leaving)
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
        lda #VM_40COL                   ; 40 columns: big letters on the 320x240 world
        sta VID_MODE
        lda #0
        sta VID_SCROLL
        sta VID_CURSOR                  ; no cursor
        jmp clear_text

port0:  sta VID_ADDR_L
        stx VID_ADDR_M
        sty VID_ADDR_H
        rts

; A random byte: a 16-bit LFSR, 8 steps at a time
random: txa
        pha
        tya
        pha
        ldy #8
        lda seed
@step:  asl
        rol seed+1
        bcc @n
        eor #$39
@n:     dey
        bne @step
        sta seed
        pla
        tay
        pla
        tax
        lda seed
        rts

; ============================================================================
; Setting up
; ============================================================================
layers_on:
        lda #1                          ; layer 0: tiles, 4 bits, 320x240, map 64 x 32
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
        lda #16                         ; the backdrop: black (the tiles' color 0)
        sta VID_BACKDROP
        lda #LM_TILES | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        lda #3                          ; sprites on, 320x240
        sta VID_SPRITES
        rts

upload: lda #<VRAM_SPRITES              ; all 64 sprites off (another program's may be left)
        ldx #>VRAM_SPRITES
        ldy #VID_INCR_1 | ^VRAM_SPRITES
        jsr port0
        ldx #0
        lda #0
@z:     sta VID_DATA
        sta VID_DATA
        inx
        bne @z
        lda #<MAP                       ; the whole map: empty tiles (rows outside the maze too)
        ldx #>MAP
        ldy #VID_INCR_1
        jsr port0
        ldx #16                         ; 64 x 32 x 2 = 4 KB
        ldy #0
@m:     lda #T_EMPTY
        sta VID_DATA
        lda #$10
        sta VID_DATA
        iny
        iny
        bne @m
        dex
        bne @m
        lda #<TILES                     ; the tiles
        ldx #>TILES
        ldy #VID_INCR_1
        jsr port0
        lda #<tile_data
        sta ptr
        lda #>tile_data
        sta ptr+1
        lda #<tile_end
        sta ptr2
        lda #>tile_end
        sta ptr2+1
        jsr copy_out
        lda #<VIMG                      ; the sprites' images
        ldx #>VIMG
        ldy #VID_INCR_1 | ^VIMG
        jsr port0
        lda #<sprite_data
        sta ptr
        lda #>sprite_data
        sta ptr+1
        lda #<sprite_end
        sta ptr2
        lda #>sprite_end
        sta ptr2+1
copy_out:                               ; ptr .. ptr2 -> VID_DATA
        ldy #0
@c:     lda ptr
        cmp ptr2
        bne @go
        lda ptr+1
        cmp ptr2+1
        beq @r
@go:    lda (ptr),y
        sta VID_DATA
        inc ptr
        bne @c
        inc ptr+1
        bne @c
@r:     rts

save_palette:                           ; the whole palette (512 bytes) -> pal_save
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

set_palette:
        lda #16 * 2                     ; entries 16..31: the board
        jsr pal_point
        ldx #0
@t:     lda pal_tiles,x
        sta VID_DATA
        inx
        cpx #32
        bne @t
        lda #64 * 2                     ; entries 64..175: the sprites (offsets 4..10, 7 x 32 bytes)
        jsr pal_point
        ldx #0
@s:     lda pal_sprites,x
        sta VID_DATA
        inx
        cpx #7 * 32
        bne @s
        rts

pal_point:                              ; port 0 to palette byte A of the first 256 ($1F000 + A)
        ldx #>(VRAM_PALETTE & $FFFF)
        ldy #VID_INCR_1 | ^VRAM_PALETTE
        jmp port0

; ============================================================================
; The interrupt: the beat (VSYNC) and the sound
; ============================================================================
irq_on: sei
        lda #<game_irq
        sta CINV
        lda #>game_irq
        sta CINV+1
        lda #VI_VSYNC
        sta VID_ISR
        sta VID_IEN
        cli
        rts

game_irq:
        lda VID_ISR
        and #VI_VSYNC
        beq @done
        sta VID_ISR
        lda #1
        sta frame_go
        jsr sound
@done:  jmp (old_cinv)

; ---- The sound -------------------------------------------------------------------------
; voice 1: the dots' blips, the jingle's lead; voice 2: the green warble, the bass;
; voice 3: sweeps (caught, death, an extra BLIP)
sound_setup:
        ldx #$18
        lda #0
@c:     sta SID,x
        dex
        bpl @c
        lda #$00                        ; voice 1: attack 0, decay 0 | sustain 15, release 4
        sta SID+5
        lda #$F4
        sta SID+6
        lda #$00
        sta SID+12
        lda #$F4
        sta SID+13
        lda #$08
        sta SID+10                      ; voice 2: pulse width $800
        lda #$00
        sta SID+19
        lda #$F6
        sta SID+20
        lda #$0F                        ; volume 15
        sta SID+24
        rts

sound_quiet:
        lda #0
        sta v1_t
        sta jl_t
        sta jb_t
        sta warble
        sta v3_t
        sta SID+4
        sta SID+11
        sta SID+18
        rts

sound:  lda jl_t                        ; the jingle: lead
        beq @nolead
        dec jl_t
        bne @bass
        ldy jl_i
        lda jingle_lead+2,y
        beq @leadend
        lda jingle_lead,y
        sta SID+0
        lda jingle_lead+1,y
        sta SID+1
        lda jingle_lead+2,y
        sta jl_t
        lda #$10                        ; triangle off/on: a new note
        sta SID+4
        lda #$11
        sta SID+4
        iny
        iny
        iny
        sty jl_i
        jmp @bass
@leadend:
        lda #$10
        sta SID+4
        lda #0
        sta jl_t
@nolead:
        lda v1_t                        ; a dot's blip
        beq @bass
        dec v1_t
        bne @bass
        lda #$20
        sta SID+4
@bass:  lda jb_t
        beq @warble
        dec jb_t
        bne @v3
        ldy jb_i
        lda jingle_bass+2,y
        beq @bassend
        lda jingle_bass,y
        sta SID+7
        lda jingle_bass+1,y
        sta SID+8
        lda jingle_bass+2,y
        sta jb_t
        lda #$20
        sta SID+11
        lda #$21
        sta SID+11
        iny
        iny
        iny
        sty jb_i
        jmp @v3
@bassend:
        lda #$20
        sta SID+11
        lda #0
        sta jb_t
@warble:
        lda warble                      ; the green time: a warble, up and down
        beq @v3
        lda fcount
        and #15
        cmp #8
        bcc @up
        eor #15
@up:    asl
        asl
        adc #$10
        sta SID+8
        lda #$41
        sta SID+11
        lda fright
        ora fright+1
        bne @v3
        lda #0
        sta warble
        lda #$40
        sta SID+11
@v3:    lda v3_t                        ; voice 3: a sweep
        beq @r
        dec v3_t
        beq @v3off
        lda v3_f
        clc
        adc v3_d
        sta v3_f
        sta SID+15
        rts
@v3off: lda v3_w
        and #$FE
        sta SID+18
@r:     rts

start_jingle:
        lda #0
        sta jl_i
        sta jb_i
        lda #1
        sta jl_t
        sta jb_t
        rts

sfx_dot:
        lda fcount                      ; two pitches, in turn: "bip", "bop"
        and #1
        tax
        lda dot_hi,x
        sta SID+1
        lda #0
        sta SID+0
        lda #$20
        sta SID+4
        lda #$21                        ; sawtooth
        sta SID+4
        lda #3
        sta v1_t
        rts
dot_hi: .byte $28, $20

sfx_debug:
        lda #1
        sta warble
        rts

sfx_catch:                              ; up
        lda #$10
        ldx #$09
        ldy #$21
        lda #20
        jmp sweep_up
sfx_extra:
        lda #24
        jmp sweep_up
sweep_up:
        sta v3_t
        lda #$10
        sta v3_f
        lda #6
        sta v3_d
        lda #$21
        jmp v3_go
sfx_death:                              ; down, long
        lda #80
        sta v3_t
        lda #$60
        sta v3_f
        lda #$FF
        sta v3_d
        lda #$81                        ; noise mixed in: it fizzles
        ; fall into v3_go
v3_go:  sta v3_w
        and #$FE
        sta SID+18
        lda v3_f
        sta SID+15
        lda v3_w
        sta SID+18
        rts

; ============================================================================
; Speech (Day 9): CHASE/READY.SMP and CHASE/OVER.SMP, if they're on the card,
; into banked RAM (banks 40 and 48); timer 2's NMI plays them
; ============================================================================
load_speech:
        lda #0
        sta spk_ready
        sta spk_over
        lda #<p_ready
        ldx #>p_ready
        ldy #40
        jsr bload
        bcs @o
        inc spk_ready
@o:     lda #<p_over
        ldx #>p_over
        ldy #48
        jsr bload
        bcs @r
        inc spk_over
@r:     rts
p_ready: .byte "CHASE/READY.SMP", 0
p_over:  .byte "CHASE/OVER.SMP", 0

; A/X = path, Y = the first bank: the file into banked RAM from $A000. C = 1: not there
bload:  sty bl_bank
        ldy #0
        jsr K_OPEN
        bcs @r
        lda #0
        sta ptr
        lda #$A0
        sta ptr+1
@byte:  jsr K_READ
        bcs @end
        ldx bl_bank
        stx RAMBANK
        ldy #0
        sta (ptr),y
        sty RAMBANK
        inc ptr
        bne @byte
        inc ptr+1
        lda ptr+1
        cmp #$C0
        bne @byte
        lda #$A0
        sta ptr+1
        inc bl_bank
        bne @byte
@end:   pha
        jsr K_CLOSE
        pla
        cmp #1
@r:     rts

; A = the bank where a sample starts: play it
say:    tax
        lda #$7F
        sta CIA2_ICR
        lda #0
        sta CIA2_CRA
        stx sm_bank
        lda BANK
        pha
        ora #1
        sta BANK
        stx RAMBANK
        lda $A004
        sta CIA2_ALO
        lda $A005
        sta CIA2_AHI
        lda #0
        sta RAMBANK
        pla
        sta BANK
        lda #<$A006
        sta sm_rd+1
        lda #>$A006
        sta sm_rd+2
        lda #<nmi_sample
        sta NMINV
        lda #>nmi_sample
        sta NMINV+1
        lda #$81
        sta CIA2_ICR
        lda #$11
        sta CIA2_CRA
        rts

nmi_sample:
        pha
        lda BANK
        pha
        ora #1
        sta BANK
        lda RAMBANK
        pha
        lda sm_bank
        sta RAMBANK
sm_rd:  lda $A006
        cmp #$10
        bcs @end
        sta SID+$18
        inc sm_rd+1
        bne @ack
        inc sm_rd+2
        lda sm_rd+2
        cmp #$C0
        bne @ack
        lda #$A0
        sta sm_rd+2
        inc sm_bank
@ack:   lda CIA2_ICR
        pla
        sta RAMBANK
        pla
        sta BANK
        pla
        rti
@end:   lda #0
        sta CIA2_CRA
        lda #$0F                        ; the volume back for the sound effects
        sta SID+$18
        jmp @ack

; ============================================================================
; Texts, variables
; ============================================================================
t_name:   .byte "CIRCUIT  CHASE", 0
t_title:  .byte "C I R C U I T   C H A S E", 0
t_cast:   .byte "BLIP VS CRASH LAG LOOP STUCK", 0
t_press:  .byte "PRESS ENTER OR START", 0
t_keys:   .byte "ARROWS/WASD/PAD  ESC: QUIT", 0
t_ready:  .byte "READY!", 0
t_over:   .byte "G A M E   O V E R", 0
t_paused: .byte "PAUSED", 0
t_score:  .byte "SCORE ", 0
t_hi:     .byte "HI ", 0
t_lives:  .byte "BLIPS ", 0
t_level:  .byte "BOARD ", 0

old_cinv:  .word 0
old_nmi:   .word 0
old_speed: .byte 0
tcol:      .byte $01
msg_x:     .byte 0
msg_w:     .byte 0
msg_row:   .byte 0
bc_flag:   .byte 0
bc_n:      .byte 0
bl_bank:   .byte 0
sm_bank:   .byte 0
v1_t:      .byte 0
jl_t:      .byte 0
jl_i:      .byte 0
jb_t:      .byte 0
jb_i:      .byte 0
warble:    .byte 0
v3_t:      .byte 0
v3_f:      .byte 0
v3_d:      .byte 0
v3_w:      .byte 0

; ---- The data (made by sw/tools/make_chase_data.py), after the code: the program starts at $1000 ----
.include "chase_data.inc"
row_lo: .repeat MAZE_H, i
        .byte <(i * MAZE_W + <maze)
        .endrep
row_hi: .repeat MAZE_H, i
        .byte >(i * MAZE_W + <maze)
        .endrep

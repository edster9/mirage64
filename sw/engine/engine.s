; ============================================================================
; Mirage 64 — the core engine (sw/engine/engine.s), version 1: graphics
; ============================================================================
; Hand-tuned 6502 routines that any program can call: the graphics BASIC
; (Phase 16) is the first, assembly programs, compiled languages and game
; engines later (ROADMAP "Later", item 4: "like Python and its C libraries").
;
; THE RULES THAT NEVER CHANGE (programs depend on them):
;   - it lives at $8000 (BASIC's memory then ends there)
;   - the entry table at $8000: 3 bytes an entry (JMP), in this order forever;
;     new routines are only ever added at the end
;   - the parameter block right after it ($8030): inputs and outputs, at fixed
;     addresses (so BASIC can POKE them, assembly STA them)
;   - zero page $80-$9F is the engine's; every routine may change A, X, Y.
;     A program that took over the machine just lets it; under BASIC (whose
;     variables fill the zero page up to $DF) the caller saves $80-$9F first and
;     puts it back after (the graphics BASIC does: sw/engine/gbasic.s)
;
; Graphics (version 1): one bitmap, 320 x 240, 256 colors (a byte a pixel), at
; video address $02000 (layer 0, behind the text). Coordinates are SIGNED 16-bit:
; what falls outside the screen is clipped away, never drawn into other memory.
;
;   $8000 INIT     A = 0: graphics off; 1: on (bitmap cleared to color 0, the
;                  text layer becomes see-through where its background is 0)
;   $8003 CLS      the whole bitmap in color E_C
;   $8006 PLOT     a pixel at (E_X0, E_Y0) in E_C
;   $8009 LINE     from (E_X0, E_Y0) to (E_X1, E_Y1) in E_C
;   $800C BOX      a rectangle's outline, corners (E_X0, E_Y0) (E_X1, E_Y1)
;   $800F FILL     a filled rectangle, the same corners
;   $8012 CIRCLE   centre (E_X0, E_Y0), radius E_R, outline
;   $8015 VERSION  -> A = the engine's version (3)
;
; Sound (version 2, Day 9): sampled sound, the way C64 games talked. A sample
; (made by sw/tools/wav2smp.py: "SMP", 1, the timer's latch, one 4-bit sample a
; byte, $FF at the end) lies in banked RAM from the start of a bank ($A000), on
; into the next banks if it's long. Timer 2 ($DD00) raises an NMI per sample;
; the handler writes it to the sound chip's volume ($D418): heard through the
; 6581's DC offset. It runs whatever the program does (BASIC included: it
; touches no zero page), and stops by itself at the end.
;
;   $8018 BLOAD    load a file into banked RAM: A/X = its path (0-terminated),
;                  Y = the first bank (from $A000, on into the next banks)
;                  -> C = 1: failed, A = the DOS's error code
;   $801B SAMPLE   A = the bank where a sample starts: play it (another one
;                  playing stops); A = 0: stop. (Playing: timer 2's CRA bit 0, $DD0E)
;
; Games (version 3, Day 9): sprites, input, sound, the beat.
; Sprites here: 16 x 16, 16 colors (the palette's first 16, or another 16 by a
; palette offset), coordinates 320 x 240, between the layers (the text stays in
; front); 64 images of 128 bytes at video address $16000.
;
;   $801E SPRITE   A = sprite (0..63): show it at (E_X0, E_Y0) with image E_C
;                  (0..63) and palette offset E_R (0: the standard 16 colors);
;                  A + 128: hide it
;   $8021 SPRDEF   A = image (0..63), X = its row (0..15): the row's 16 pixels
;                  from 16 characters at E_X1 ("." or "0": see-through, "1".."9",
;                  "A".."F": colors)
;   $8024 HIT      A, X = two sprites -> A = 1 (and Z clear) if both are shown and
;                  overlap (their middles within 14 pixels), else 0
;   $8027 JOY      A = 1 or 2 -> A = that pad as a C64 joystick: 1 up, 2 down,
;                  4 left, 8 right, 16 fire (CROSS, SQUARE); joystick 1 is also the
;                  arrow keys, with SPACE or CTRL as fire
;   $802A SOUND    A = voice (1..3), X = note (0..83: 12 a octave, 48 = middle C),
;                  Y = wave (1 triangle, 2 saw, 4 pulse, 8 noise), E_C = length
;                  (0..15: how long it takes to fade): the SID's own envelope ends it
;   $802D VSYNC    wait for the next picture (60 a second): the beat of a game
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

BITMAP  = $02000                ; video address of the bitmap
STEP1   = VID_INCR_1
STEP320 = $E0                   ; the port's step code 14: one row down
SCR_W   = 320
SCR_H   = 240

; ---- Zero page (the engine's: $80-$9F) ----------------------------------------
lx0     = $80                   ; (2) a line, clipped: from (lx0, ly0) to (lx1, ly1)
ly0     = $82
lx1     = $83                   ; (2)
ly1     = $85
ddx     = $86                   ; (2)
ady     = $88
adx     = $89
lcol    = $8A
lerr    = $8B
up      = $8C
ax0     = $8D                   ; (2) set_addr's x
sa_t    = $8F
tmp     = $90
tmp2    = $91
cx      = $92                   ; (2) circle: the centre (signed)
cy      = $94                   ; (2)
px      = $96                   ; (2) a point to plot (signed)
py      = $98                   ; (2)
cxo     = $9A                   ; circle: x, y offsets, error (signed 16)
cyo     = $9B
cerr    = $9C                   ; (2)
depth   = $9E                   ; clipping: how deep the halving goes
cnt     = $9F

.ifndef GBASIC                 ; (the graphics BASIC puts its own 3 bytes before it)
.segment "LOADADDR"
        .word $8000
.segment "CODE"
.endif

; ---- The entry table ($8000) ---------------------------------------------------
        jmp e_init
        jmp e_cls
        jmp e_plot
        jmp e_line
        jmp e_box
        jmp e_fill
        jmp e_circle
        jmp e_version
        jmp e_bload             ; $8018 (version 2)
        jmp e_sample            ; $801B
        jmp e_sprite            ; $801E (version 3)
        jmp e_sprdef            ; $8021
        jmp e_hit               ; $8024
        jmp e_joy               ; $8027
        jmp e_sound             ; $802A
        jmp e_vsync             ; $802D (the table is full: the parameter block follows)

; ---- The parameter block ($8030) -------------------------------------------------
E_X0:   .word 0
E_Y0:   .word 0
E_X1:   .word 0
E_Y1:   .word 0
E_C:    .byte 1
E_R:    .word 0
        .res 5, 0
; (keep: the block's addresses are part of the rules)
.assert E_X0 = $8030, error, "the parameter block moved"
.assert E_R = $8039, error, "the parameter block moved"

; working storage ($8040-$810F)
wx0:    .word 0                 ; a line's ends (signed 16-bit), for clipping
wy0:    .word 0
wx1:    .word 0
wy1:    .word 0
STKMAX  = 24
stk:    .res 8 * STKMAX         ; the halves still to do: wx0..wy1 each
        .res 8, 0
.assert wx0 = $8040, error, "the working storage moved"
.assert * = $8110, error, "the working storage's size changed"
fvec    = cxo                   ; (2) where to jump into the run of STAs (zero page:
                                ;     JMP (ind) must not straddle a page)

e_version:
        lda #3
        rts

; ============================================================================
; SPRITE, SPRDEF, HIT, JOY, SOUND, VSYNC (version 3)
; ============================================================================
SIMG    = $16000                ; the sprites' 64 images, 128 bytes each

e_sprite:
        tax
        and #63
        sta tmp                 ; the sprite
        asl                     ; its attributes: $1F800 + n x 8
        asl
        asl
        sta VID_ADDR_L
        lda tmp
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #>(VRAM_SPRITES & $FFFF)
        sta VID_ADDR_M
        lda #VID_INCR_1 | ^VRAM_SPRITES
        sta VID_ADDR_H
        ldy tmp
        txa
        bpl @show
        lda #0                  ; hide: Z = 0 (off)
        sta sp_on,y
        ldx #8
@z:     sta VID_DATA
        dex
        bne @z
        rts
@show:  lda #1
        sta sp_on,y
        lda E_X0
        sta sp_xl,y
        lda E_X0+1
        sta sp_xh,y
        lda E_Y0
        sta sp_yl,y
        lda E_Y0+1
        sta sp_yh,y
        lda E_C                 ; +0: the image's address / 32: (SIMG + image x 128) >> 5
        and #63
        asl
        asl
        sta VID_DATA            ; (SIMG >> 5 = $B00: its low byte is 0)
        lda #(SIMG >> 13) & 15  ; +1: address bits 16..13, 4 bits a pixel
        sta VID_DATA
        lda E_X0                ; +2..+5: X, Y
        sta VID_DATA
        lda E_X0+1
        sta VID_DATA
        lda E_Y0
        sta VID_DATA
        lda E_Y0+1
        sta VID_DATA
        lda #SZ_MIDDLE          ; +6: between the layers
        sta VID_DATA
        lda E_R                 ; +7: 16 x 16, the palette offset
        and #15
        ora #(SS_16 << 6) | (SS_16 << 4)
        sta VID_DATA
        lda #3                  ; the sprites on (320 x 240)
        sta VID_SPRITES
        rts

e_sprdef:
        and #63                 ; video address $16000 + image x 128 + row x 8
        sta tmp
        lsr
        clc
        adc #$60
        sta VID_ADDR_M
        lda tmp
        ror                     ; (bit 0 -> C -> bit 7)
        lda #0
        ror
        sta tmp
        txa
        and #15
        asl
        asl
        asl
        ora tmp
        sta VID_ADDR_L
        lda #VID_INCR_1 | ^SIMG
        sta VID_ADDR_H
        lda E_X1
        sta lx0
        lda E_X1+1
        sta lx0+1
        ldy #0
@px:    lda (lx0),y             ; two characters -> one byte
        jsr @nib
        asl
        asl
        asl
        asl
        sta tmp
        iny
        lda (lx0),y
        jsr @nib
        ora tmp
        sta VID_DATA
        iny
        cpy #16
        bne @px
        rts
@nib:   cmp #'A'
        bcs @hex
        sec
        sbc #'0'
        bcc @zero               ; (".", " ", anything below "0": see-through)
        cmp #10
        bcc @r
@zero:  lda #0
@r:     rts
@hex:   sbc #'A' - 10           ; (C = 1)
        cmp #16
        bcs @zero
        rts

e_hit:  and #63
        tay
        txa
        and #63
        tax
        lda sp_on,y
        and sp_on,x
        beq @no
        lda sp_xl,y             ; |xa - xb| < 14
        sec
        sbc sp_xl,x
        sta tmp
        lda sp_xh,y
        sbc sp_xh,x
        jsr @near
        bcs @no
        lda sp_yl,y
        sec
        sbc sp_yl,x
        sta tmp
        lda sp_yh,y
        sbc sp_yh,x
        jsr @near
        bcs @no
        lda #1
        rts
@no:    lda #0
        rts
@near:  bpl @pos                ; A:tmp = a difference -> C = 0 if within 13 either way
        cmp #$FF
        bne @far
        lda tmp
        cmp #256 - 13
        bcc @far
        clc
        rts
@pos:   bne @far
        lda tmp
        cmp #14
        rts
@far:   sec
        rts

e_joy:  cmp #2
        beq @two
        lda PAD1                ; joystick 1: pad 1 ...
        sta tmp
        lda PAD1H
        sta tmp2
        lda #0                  ; ... and the keyboard
        sta lcol
        lda KBD_KEYS + $52 / 8
        and #1 << ($52 & 7)     ; up
        beq @k1
        lda #$10
        ora tmp
        sta tmp
@k1:    lda KBD_KEYS + $51 / 8
        and #1 << ($51 & 7)     ; down
        beq @k2
        lda #$40
        ora tmp
        sta tmp
@k2:    lda KBD_KEYS + $50 / 8
        and #1 << ($50 & 7)     ; left
        beq @k3
        lda #$80
        ora tmp
        sta tmp
@k3:    lda KBD_KEYS + $4F / 8
        and #1 << ($4F & 7)     ; right
        beq @k4
        lda #$20
        ora tmp
        sta tmp
@k4:    lda KBD_KEYS + $2C / 8  ; space, or left / right CTRL: fire
        and #1 << ($2C & 7)
        bne @kf
        lda KBD_MODS
        and #%00010001
        beq @pad
@kf:    lda #$40
        ora tmp2
        sta tmp2
        bne @pad
@two:   lda PAD2
        sta tmp
        lda PAD2H
        sta tmp2
@pad:   lda #0                  ; pad bits (4 UP 5 RIGHT 6 DOWN 7 LEFT) -> 1 2 4 8, fire 16
        sta lcol
        lda tmp
        and #$10
        beq @j1
        lda #1
        sta lcol
@j1:    lda tmp
        and #$40
        beq @j2
        lda #2
        ora lcol
        sta lcol
@j2:    lda tmp
        and #$80
        beq @j3
        lda #4
        ora lcol
        sta lcol
@j3:    lda tmp
        and #$20
        beq @j4
        lda #8
        ora lcol
        sta lcol
@j4:    lda tmp2
        and #$C0                ; CROSS or SQUARE
        beq @j5
        lda #16
        ora lcol
        sta lcol
@j5:    lda lcol
        rts

e_sound:
        sec                     ; the voice's registers: SID + (voice - 1) x 7
        sbc #1
        and #3
        cmp #3
        bcc @v
        lda #2
@v:     sta tmp
        asl
        asl
        asl
        sec
        sbc tmp
        sta tmp                 ; (x 7)
        sty lcol                ; the wave
        txa                     ; the note: octave and semitone
        cmp #84
        bcc @n
        lda #83
@n:     ldx #0
@oct:   cmp #12
        bcc @semi
        sbc #12
        inx
        bne @oct
@semi:  tay
        lda note_lo,y           ; octave 6's frequency, halved (6 - octave) times
        sta lx1
        lda note_hi,y
        sta lx1+1
@half:  cpx #6
        bcs @set
        lsr lx1+1
        ror lx1
        inx
        bne @half
@set:   ldx tmp
        lda lx1
        sta SID+0,x
        lda lx1+1
        sta SID+1,x
        lda #0                  ; pulse width $800
        sta SID+2,x
        lda #8
        sta SID+3,x
        lda E_C                 ; attack 0, decay = the length; sustain 0, release the same
        and #15
        sta SID+5,x
        sta SID+6,x
        lda lcol                ; the wave: 1 2 4 8 -> control bits 4..7
        asl
        asl
        asl
        asl
        sta SID+4,x             ; (gate off: the envelope starts again)
        ora #1
        sta SID+4,x             ; gate on
        lda SID_VOL_SHADOW      ; (the volume: VOLUME's, 15 at the start)
        sta SID+$18
        rts
SID_VOL_SHADOW = sm_vol
note_lo: .byte <17822, <18882, <20005, <21195, <22455, <23790, <25205, <26703, <28291, <29974, <31756, <33645
note_hi: .byte >17822, >18882, >20005, >21195, >22455, >23790, >25205, >26703, >28291, >29974, >31756, >33645

e_vsync:
        lda VID_FRAME
@w:     cmp VID_FRAME
        beq @w
        rts

; ============================================================================
; BLOAD, SAMPLE (version 2)
; ============================================================================
e_bload:
        sta bl_path
        stx bl_path+1
        sty bl_bank
bload_go:                       ; (the graphics BASIC: bl_path, bl_bank set)
        lda bl_path
        ldx bl_path+1
        ldy #0
        jsr K_OPEN
        bcs @r
        lda #$00
        sta lx0
        lda #$A0
        sta lx0+1
@byte:  jsr K_READ
        bcs @end                ; (C = 1: the end, A = 0; or an error)
        ldx bl_bank
        stx RAMBANK             ; (writes to $A000-$BFFF go to that bank's RAM)
        ldy #0
        sta (lx0),y
        sty RAMBANK
        inc lx0
        bne @byte
        inc lx0+1
        lda lx0+1
        cmp #$C0
        bne @byte
        lda #$A0                ; the end of the window: the next bank
        sta lx0+1
        inc bl_bank
        bne @byte
@end:   pha
        jsr K_CLOSE
        pla
        cmp #1                  ; A = 0 (the end): C = 0; an error code: C = 1
@r:     rts

e_sample:
        tax
        lda #$7F                ; timer 2's NMI off while we set up (or: stop)
        sta CIA2_ICR
        lda #0
        sta CIA2_CRA
        txa
        beq @r
        stx sm_bank
        lda BANK                ; the sample's header: the timer's latch
        pha
        ora #1                  ; (the window shows banked RAM to reads with BASIC off)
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
        lda #<$A006             ; the first sample
        sta sm_rd+1
        lda #>$A006
        sta sm_rd+2
        lda #<nmi_sample        ; the NMI (through the kernel's vector)
        sta NMINV
        lda #>nmi_sample
        sta NMINV+1
        lda #$81                ; timer A's run-outs raise the NMI
        sta CIA2_ICR
        lda #$11                ; START, LOAD
        sta CIA2_CRA
@r:     rts

; One sample per NMI. No zero page: it may come in the middle of anything.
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
sm_rd:  lda $A006               ; (the address moves along: changed in place)
        cmp #$10
        bcs @end                ; ($FF: the end)
        ora sm_hi
        sta SID+$18             ; the volume: the sample
        inc sm_rd+1
        bne @ack
        inc sm_rd+2
        lda sm_rd+2
        cmp #$C0
        bne @ack
        lda #$A0                ; the end of the window: the next bank
        sta sm_rd+2
        inc sm_bank
@ack:   lda CIA2_ICR            ; acknowledge (reading does)
        pla
        sta RAMBANK
        pla
        sta BANK
        pla
        rti
@end:   lda #0                  ; the end: stop
        sta CIA2_CRA
        beq @ack

bl_path: .word 0
bl_bank: .byte 0
sm_bank: .byte 0
sm_hi:   .byte 0                ; the volume register's upper bits (the filter's modes)
sm_vol:  .byte 15               ; SOUND's volume (VOLUME)
sp_on:   .res 64                ; the sprites as SPRITE left them (for HIT)
sp_xl:   .res 64
sp_xh:   .res 64
sp_yl:   .res 64
sp_yh:   .res 64

; ============================================================================
; INIT, CLS
; ============================================================================
e_init: cmp #0
        bne @on
        lda #LM_OFF
        sta VID_L0+LR_CONFIG
        lda VID_BACKDROP        ; the text's background back from the backdrop
        asl
        asl
        asl
        asl
        sta tmp
        lda SCR_COLOR
        and #$0F
        ora tmp
        sta SCR_COLOR
        lda #0
        sta VID_BACKDROP
        jmp recolor
@on:    lda SCR_COLOR           ; the text's background color becomes the backdrop,
        lsr                     ; and the text background see-through (color 0):
        lsr                     ; the picture shows between the letters
        lsr
        lsr
        sta VID_BACKDROP
        lda SCR_COLOR
        and #$0F
        sta SCR_COLOR
        jsr recolor
        lda #<(BITMAP >> 9)
        sta VID_L0+LR_TILEBASE
        lda #0
        sta VID_L0+LR_HSCROLL
        sta VID_L0+LR_HSCROLL+1
        sta VID_L0+LR_VSCROLL
        sta VID_L0+LR_VSCROLL+1
        sta E_C
        jsr e_cls
        lda #1
        sta E_C
        lda #LM_BITMAP | LD_8BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG
        rts

; every character cell's colors = SCR_COLOR (32 rows x 128 cells; colors at odd addresses)
recolor:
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
        rts

e_cls:  lda #<BITMAP
        sta VID_ADDR_L
        lda #>BITMAP
        sta VID_ADDR_M
        lda #STEP1 | ^BITMAP
        sta VID_ADDR_H
        lda #<240               ; 240 rows of 320
        sta cnt
        lda E_C
@r:     ldx #0
@a:     sta VID_DATA            ; 256 ...
        sta VID_DATA
        sta VID_DATA
        sta VID_DATA
        inx
        inx
        inx
        inx
        bne @a
        ldx #64
@b:     sta VID_DATA            ; ... + 64
        dex
        bne @b
        dec cnt
        bne @r
        rts

; ============================================================================
; PLOT
; ============================================================================
e_plot: lda E_X0
        sta px
        lda E_X0+1
        sta px+1
        lda E_Y0
        sta py
        lda E_Y0+1
        sta py+1
        lda E_C
        sta lcol
; plot (px, py) in lcol, if it is on the screen
plot_c: lda px+1                ; 0 <= x < 320
        bmi @r
        cmp #>SCR_W
        bcc @xok
        bne @r
        lda px
        cmp #<SCR_W
        bcs @r
@xok:   lda py+1                ; 0 <= y < 240
        bne @r
        ldy py
        cpy #SCR_H
        bcs @r
        lda px
        sta ax0
        lda px+1
        sta ax0+1
        lda #STEP1
        jsr set_addr
        lda lcol
        sta VID_DATA
@r:     rts

; Port 0 at pixel (ax0, row Y), step A
set_addr:
        sta sa_t
        clc
        lda YLO,y
        adc ax0
        sta VID_ADDR_L
        lda YHI,y
        adc ax0+1
        sta VID_ADDR_M
        lda YBK,y               ; address bit 16 (+ the carry)
        adc #0
        ora sa_t
        sta VID_ADDR_H
        rts

; ============================================================================
; LINE: clipped by halving (no multiplications): a line wholly on the screen is
; drawn; wholly off one side, dropped; otherwise cut in two at its middle and
; each half treated the same way.
; ============================================================================
e_line: ldx #7
@c:     lda E_X0,x
        sta wx0,x
        dex
        bpl @c
        lda E_C
        sta lcol
        lda #0
        sta depth
clip:   ; outside codes of both ends: bit 0 left, 1 right, 2 above, 3 below
        ldx #0
        jsr outcode
        sta tmp
        ldx #4
        jsr outcode
        sta tmp2
        and tmp
        beq @some
        jmp @next               ; both off the same side: nothing to draw
@some:  lda tmp
        ora tmp2
        bne @split
        ; wholly on the screen: draw it
        lda wx0
        sta lx0
        lda wx0+1
        sta lx0+1
        lda wy0
        sta ly0
        lda wx1
        sta lx1
        lda wx1+1
        sta lx1+1
        lda wy1
        sta ly1
        jsr line
        jmp @next
@split: ; both ends within one pixel of each other: plot what's visible
        sec
        lda wx1
        sbc wx0
        tax
        lda wx1+1
        sbc wx0+1
        jsr small
        bcc @half
        sec
        lda wy1
        sbc wy0
        tax
        lda wy1+1
        sbc wy0+1
        jsr small
        bcc @half
        lda wx0                 ; a single point
        sta px
        lda wx0+1
        sta px+1
        lda wy0
        sta py
        lda wy0+1
        sta py+1
        jsr plot_c
        lda wx1
        sta px
        lda wx1+1
        sta px+1
        lda wy1
        sta py
        lda wy1+1
        sta py+1
        jsr plot_c
        jmp @next
@half:  ; the middle: m = (a + b) / 2 (signed); push the second half, do the first
        ldx depth
        cpx #STKMAX
        bcs @next               ; (too deep: give up on this piece)
        txa
        asl
        asl
        asl
        tax                     ; X: this level's 8 bytes on the stack
        clc
        lda wx0
        adc wx1
        sta tmp
        lda wx0+1
        adc wx1+1
        cmp #$80                ; (signed halving: keep the sign)
        ror
        ror tmp
        sta stk+1,x             ; second half starts at the middle ...
        lda tmp
        sta stk,x
        clc
        lda wy0
        adc wy1
        sta tmp
        lda wy0+1
        adc wy1+1
        cmp #$80
        ror
        ror tmp
        sta stk+3,x
        lda tmp
        sta stk+2,x
        lda wx1                 ; ... and ends where the line ends
        sta stk+4,x
        lda wx1+1
        sta stk+5,x
        lda wy1
        sta stk+6,x
        lda wy1+1
        sta stk+7,x
        lda stk,x               ; first half: from the start to the middle
        sta wx1
        lda stk+1,x
        sta wx1+1
        lda stk+2,x
        sta wy1
        lda stk+3,x
        sta wy1+1
        inc depth
        jmp clip
@next:  ldx depth               ; the next half waiting, if any
        beq @done
        dec depth
        dex
        txa
        asl
        asl
        asl
        tax
        ldy #0
@p:     lda stk,x
        sta wx0,y
        inx
        iny
        cpy #8
        bne @p
        jmp clip
@done:  rts

; A (high) X (low): is |value| <= 1?  -> C = 1 yes
small:  cmp #0
        bne @neg
        cpx #2
        bcc @y                  ; 0 or 1
        clc
        rts
@neg:   cmp #$FF
        bne @n
        cpx #$FF                ; -1
        beq @y
@n:     clc
        rts
@y:     sec
        rts

; The outside code of the point at wx0+X (X = 0: the start, 4: the end)
outcode:
        lda #0
        sta sa_t
        lda wx0+1,x             ; x < 0: left
        bpl @x1
        lda #1
        sta sa_t
        jmp @y
@x1:    cmp #>SCR_W             ; x >= 320: right
        bcc @y
        bne @r
        lda wx0,x
        cmp #<SCR_W
        bcc @y
@r:     lda #2
        sta sa_t
@y:     lda wy0+1,x             ; y < 0: above
        bpl @y1
        lda sa_t
        ora #4
        rts
@y1:    bne @b                  ; y >= 256: below
        lda wy0,x
        cmp #SCR_H
        bcc @in
@b:     lda sa_t
        ora #8
        rts
@in:    lda sa_t
        rts

; ---- A line wholly on the screen (SPIN3D's: the port walks along it) ----------
line:   sec
        lda lx1
        sbc lx0
        sta ddx
        lda lx1+1
        sbc lx0+1
        sta ddx+1
        bpl @r2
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
        adc #1
        inc up
@dn:    sta ady
        lda ddx+1
        bne @long
        lda ddx
        cmp ady
        bcs xmajor
        jmp ymajor
@long:  jmp line_long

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

xmajor: lda lx0
        sta ax0
        lda lx0+1
        sta ax0+1
        ldy ly0
        lda #STEP1
        jsr set_addr
        ldx lcol
        ldy ddx
        iny
        lda up
        bne @u
        lda ddx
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
xmd_st: adc ddx
        sta lerr
        lda VID_ADDR_L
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
        lda VID_ADDR_L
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

ymajor: lda up
        beq @down
        jsr swap_ends
        lda #0
        sec
        sbc ddx
        sta ddx
        lda #0
        sbc ddx+1
        sta ddx+1
@down:  lda ddx+1
        sta up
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
        lda VID_ADDR_L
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
        lda VID_ADDR_L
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

; 256 or more across: two halves (the middle kept on the stack: lines nest once)
line_long:
        lda lx1
        pha
        lda lx1+1
        pha
        lda ly1
        pha
        clc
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
        lda lx1
        pha
        lda lx1+1
        pha
        lda ly1
        pha
        jsr line
        pla
        sta ly0
        pla
        sta lx0+1
        pla
        sta lx0
        pla
        sta ly1
        pla
        sta lx1+1
        pla
        sta lx1
        jmp line

; ============================================================================
; BOX and FILL: the rectangle clamped to the screen
; ============================================================================
; corners sorted and clamped -> lx0..lx1 (x), ly0..ly1 (y); C = 1: nothing visible
rect:   ldx #7
@c:     lda E_X0,x
        sta wx0,x
        dex
        bpl @c
        ldx #0                  ; x: sort, clamp to 0..319
        jsr sort_pair
        ldx #2                  ; y: sort, clamp to 0..239
        jsr sort_pair
        ; wholly off the screen?
        lda wx1+1
        bmi @off                ; right edge < 0
        lda wy1+1
        bmi @off
        lda wx0+1
        bmi @x0z
        cmp #>SCR_W
        bcc @x0k
        bne @off
        lda wx0
        cmp #<SCR_W
        bcs @off
        bcc @x0k
@x0z:   lda #0
        sta wx0
        sta wx0+1
@x0k:   lda wy0+1
        bmi @y0z
        bne @off
        lda wy0
        cmp #SCR_H
        bcs @off
        bcc @y0k
@y0z:   lda #0
        sta wy0
        sta wy0+1
@y0k:   lda wx1+1               ; clamp the far corner
        cmp #>SCR_W
        bcc @x1k
        bne @x1c
        lda wx1
        cmp #<SCR_W
        bcc @x1k
@x1c:   lda #<(SCR_W - 1)
        sta wx1
        lda #>(SCR_W - 1)
        sta wx1+1
@x1k:   lda wy1+1
        bne @y1c
        lda wy1
        cmp #SCR_H
        bcc @y1k
@y1c:   lda #SCR_H - 1
        sta wy1
        lda #0
        sta wy1+1
@y1k:   clc
        rts
@off:   sec
        rts

; sort the pair wx0+X / wx1+X (signed 16) so that the first is the smaller
sort_pair:
        lda wx0,x
        cmp wx1,x
        lda wx0+1,x
        sbc wx1+1,x
        bvc @nv
        eor #$80
@nv:    bmi @ok                 ; first < second
        lda wx0,x
        pha
        lda wx1,x
        sta wx0,x
        pla
        sta wx1,x
        lda wx0+1,x
        pha
        lda wx1+1,x
        sta wx0+1,x
        pla
        sta wx1+1,x
@ok:    rts

e_fill: jsr rect
        bcs @r
        ; width - 1 = wx1 - wx0 (0..319): jump into a run of STAs, a row at a time
        sec
        lda wx1
        sbc wx0
        tax
        lda wx1+1
        sbc wx0+1
        beq @n
        lda FV2_L,x
        sta fvec
        lda FV2_H,x
        sta fvec+1
        jmp @go
@n:     lda FV_L,x
        sta fvec
        lda FV_H,x
        sta fvec+1
@go:    lda wx0
        sta ax0
        lda wx0+1
        sta ax0+1
        ldy wy0
@row:   lda #STEP1
        jsr set_addr
        lda E_C
        jsr jfvec
        cpy wy1
        iny
        bcc @row
@r:     rts
jfvec:  jmp (fvec)

e_box:  jsr rect
        bcs @r
        ; the four sides, each clipped by the line routine (the original corners)
        lda E_C
        sta lcol
        ldx #7
@c:     lda E_X0,x              ; top: (x0,y0)-(x1,y0)
        sta wx0,x
        dex
        bpl @c
        lda E_Y0
        sta wy1
        lda E_Y0+1
        sta wy1+1
        jsr side
        lda E_Y1                ; bottom: (x0,y1)-(x1,y1)
        sta wy0
        sta wy1
        lda E_Y1+1
        sta wy0+1
        sta wy1+1
        jsr side
        lda E_X0                ; left: (x0,y0)-(x0,y1)
        sta wx1
        lda E_X0+1
        sta wx1+1
        lda E_Y0
        sta wy0
        lda E_Y0+1
        sta wy0+1
        jsr side
        lda E_X1                ; right: (x1,y0)-(x1,y1)
        sta wx0
        sta wx1
        lda E_X1+1
        sta wx0+1
        sta wx1+1
        jsr side
@r:     rts
side:   ldx #7                  ; (keep the working ends: clip changes them)
@s:     lda wx0,x
        pha
        dex
        bpl @s
        lda #0
        sta depth
        jsr clip
        ldx #0
@l:     pla
        sta wx0,x
        inx
        cpx #8
        bne @l
        rts

; ============================================================================
; CIRCLE: the midpoint algorithm, eight points at a time, each one clipped
; ============================================================================
e_circle:
        lda E_C
        sta lcol
        lda E_X0
        sta cx
        lda E_X0+1
        sta cx+1
        lda E_Y0
        sta cy
        lda E_Y0+1
        sta cy+1
        lda E_R+1               ; radius 0..255
        bne @r
        lda E_R
        sta cxo                 ; x = r, y = 0, err = 1 - r
        lda #0
        sta cyo
        sec
        lda #1
        sbc E_R
        sta cerr
        lda #0
        sbc #0
        sta cerr+1
@lp:    lda cxo
        cmp cyo
        bcc @r                  ; until y > x
        jsr eight
        inc cyo                 ; y += 1
        lda cerr+1
        bmi @in                 ; err < 0: err += 2y + 1
        dec cxo                 ; else x -= 1, err += 2 (y - x) + 1
        sec
        lda cyo
        sbc cxo
        sta tmp
        lda #0
        sbc #0
        sta tmp2
        asl tmp
        rol tmp2
        jmp @add
@in:    lda cyo
        sta tmp
        lda #0
        sta tmp2
        asl tmp
        rol tmp2
@add:   sec                     ; + 1
        lda cerr
        adc tmp
        sta cerr
        lda cerr+1
        adc tmp2
        sta cerr+1
        jmp @lp
@r:     rts

; the eight points (cx +- a, cy +- b) for (a, b) = (x, y) and (y, x)
eight:  lda cxo
        ldx cyo
        jsr four
        lda cyo
        ldx cxo
four:   sta tmp                 ; a (0..255)
        stx tmp2                ; b
        jsr x_plus
        jsr y_plus
        jsr plot_c              ; (+a, +b)
        jsr x_minus
        jsr plot_c              ; (-a, +b)
        jsr y_minus
        jsr plot_c              ; (-a, -b)
        jsr x_plus
        jmp plot_c              ; (+a, -b)
x_plus: clc
        lda cx
        adc tmp
        sta px
        lda cx+1
        adc #0
        sta px+1
        rts
x_minus:
        sec
        lda cx
        sbc tmp
        sta px
        lda cx+1
        sbc #0
        sta px+1
        rts
y_plus: clc
        lda cy
        adc tmp2
        sta py
        lda cy+1
        adc #0
        sta py+1
        rts
y_minus:
        sec
        lda cy
        sbc tmp2
        sta py
        lda cy+1
        sbc #0
        sta py+1
        rts

; ============================================================================
; Tables
; ============================================================================
YLO:
.repeat SCR_H, i
        .byte <(BITMAP + i * 320)
.endrep
YHI:
.repeat SCR_H, i
        .byte >((BITMAP + i * 320) & $FFFF)
.endrep
YBK:                            ; (rows from 180 on lie above video address $FFFF)
.repeat SCR_H, i
        .byte ^(BITMAP + i * 320)
.endrep

fill_top:
.repeat SCR_W
        sta VID_DATA
.endrep
fill_end:
        rts
FV_L:
.repeat 256, i
        .byte <(fill_end - 3 * (i + 1))
.endrep
FV_H:
.repeat 256, i
        .byte >(fill_end - 3 * (i + 1))
.endrep
FV2_L:
.repeat 64, i
        .byte <(fill_end - 3 * (i + 257))
.endrep
FV2_H:
.repeat 64, i
        .byte >(fill_end - 3 * (i + 257))
.endrep

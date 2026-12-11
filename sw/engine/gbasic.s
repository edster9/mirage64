; ============================================================================
; Mirage 64 — the graphics BASIC (sw/engine/gbasic.s), version 1
; ============================================================================
;     RUN "GBASIC"           installs it (BASIC keeps ~31,500 bytes for programs)
;
;     GRAPHICS 1             the 320 x 240 picture on (256 colors), behind the text
;     GRAPHICS 0             off again
;     CLS [c]                the whole picture in color c (0: see-through)
;     COLOR c                the color for what follows
;     PLOT x,y[,c]           a point
;     LINE x1,y1,x2,y2[,c]   a line
;     BOX x1,y1,x2,y2[,c]    a rectangle
;     FILL x1,y1,x2,y2[,c]   a filled rectangle
;     CIRCLE x,y,r[,c]       a circle (radius up to 255)
;     PAD(n)                 pad n's buttons (1 = pressed; see PAD1 in mirage64.inc)
;     SAMPLE "F.SMP",b       (Day 9) load a sample (sw/tools/wav2smp.py) into banked RAM, bank b on
;     SAMPLE b               play the sample in bank b (it plays on while the program runs)
;     SAMPLE 0               stop it
; Version 2 (Day 9): games
;     SPRITE n,x,y[,i[,p]]   show sprite n (0..63, 16 x 16) at x,y (320 x 240) with image i (else n),
;                            palette offset p (0: the standard 16 colors); SPRITE n: hide it
;     SPRDEF i,row,"...."    image i (0..63), row (0..15): 16 pixels, "." see-through, 1..9, A..F colors
;     HIT(a,b)               1 if sprites a and b overlap, else 0
;     JOY(n)                 pad n as a C64 joystick: 1 up 2 down 4 left 8 right 16 fire
;                            (JOY(1): the arrow keys too, SPACE or CTRL fire)
;     KEY(c)                 1 if key c is held (USB key numbers: 4 = A ... 40 = Enter, 44 = space)
;     VSYNC                  wait for the next picture (1/60 s): the beat of a game
;     SOUND v,n,w[,l]        voice v (1..3), note n (0..83, 48 = middle C), wave w (1 triangle,
;                            2 saw, 4 pulse, 8 noise), fading in l (0..15, else 8)
;     VOLUME v               the sound's volume (0..15)
;     LOCATE r,c             where PRINT goes next: row r (0..29), column c
;     PALETTE n,r,g,b        color n (0..255) = red, green, blue (0..15 each)
;
; Coordinates may lie off the screen (-32768..32767): what's outside is cut off.
;
; The first client of the core engine (sw/engine/engine.s, at $8000): this file
; is the engine plus the BASIC side: new keywords through BASIC's extension
; hooks (sw/basic/mirage_extra.s), the arguments read with BASIC's own routines,
; and a call to the engine. The file loads at $7FFD: RUN "GBASIC" jumps there,
; to `install`. BASIC's cold start (NEW is not one: RUN "GAMES/..." and the
; games' exits are) switches it off again: RUN "GBASIC" once more.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"
.include "basic_syms.inc"       ; BASIC's routines and variables (made from the ROM's labels)

GBASIC = 1
TOP     = $7800                 ; BASIC's memory ends here now (version 2: the BASIC side below the engine)

.segment "LOADADDR"
        .word TOP
.segment "CODE"
        jmp install             ; ($7800)

; ============================================================================
; Install
; ============================================================================
install:
        lda #<x_token
        sta XVEC_TOKEN
        lda #>x_token
        sta XVEC_TOKEN+1
        lda #<x_list
        sta XVEC_LIST
        lda #>x_list
        sta XVEC_LIST+1
        lda #<x_stmt
        sta XVEC_STMT
        lda #>x_stmt
        sta XVEC_STMT+1
        lda #<x_func
        sta XVEC_FUNC
        lda #>x_func
        sta XVEC_FUNC+1
        lda #<TOP               ; BASIC's memory ends below us
        sta MEMSIZ
        sta FRETOP
        lda #>TOP
        sta MEMSIZ+1
        sta FRETOP+1
        lda #1
        sta gcol
        ; (not BASIC's CLR: it resets the CPU's stack, which is only safe inside a
        ;  running statement; called from the monitor it lost its way back)
        lda #<t_hello
        ldy #>t_hello
        jmp STROUT
t_hello: .byte 13, 10, "GRAPHICS BASIC V2", 13, 10, 0

; ============================================================================
; The keywords: the names, the last letter marked ($80); then a 0
; ============================================================================
KW:     .byte "GRAPHIC", 'S' | $80      ; 1
        .byte "CL", 'S' | $80           ; 2
        .byte "COLO", 'R' | $80         ; 3
        .byte "PLO", 'T' | $80          ; 4
        .byte "LIN", 'E' | $80          ; 5
        .byte "BO", 'X' | $80           ; 6
        .byte "FIL", 'L' | $80          ; 7
        .byte "CIRCL", 'E' | $80        ; 8
        .byte "PA", 'D' | $80           ; 9: a function
        .byte "SAMPL", 'E' | $80        ; 10: a statement (Day 9; after PAD: saved programs keep their numbers)
        .byte "SPRIT", 'E' | $80        ; 11 (version 2: statements 11..17, functions 18..20)
        .byte "SPRDE", 'F' | $80        ; 12
        .byte "VSYN", 'C' | $80         ; 13
        .byte "SOUN", 'D' | $80         ; 14
        .byte "VOLUM", 'E' | $80        ; 15
        .byte "LOCAT", 'E' | $80        ; 16
        .byte "PALETT", 'E' | $80       ; 17
        .byte "HI", 'T' | $80           ; 18: functions
        .byte "JO", 'Y' | $80           ; 19
        .byte "KE", 'Y' | $80           ; 20
        .byte 0
NSTMT   = 8                             ; 1..8 statements, 9 a function, 10 a statement
KW_SAMPLE = 10

; Typing: is the word at INPUTBUFFERX + X one of ours?
x_token:
        stx xs
        ldy #0
        lda #1
        sta xn
@kw:    ldx xs
@ch:    lda KW,y
        beq @none               ; (the end of the list)
        and #$7F
        cmp INPUTBUFFERX,x
        bne @skip
        lda KW,y
        bmi @match              ; its last letter: a match
        iny
        inx
        bne @ch
@skip:  lda KW,y                ; on to the next name
        iny
        cmp #$80
        bcc @skip
        inc xn
        bne @kw
@match: lda xn                  ; X: on its last letter
        sec
        rts
@none:  ldx xs
        clc
        rts

; LIST: print name A but its last letter; return that one
x_list: tax
        ldy #0
@find:  dex
        beq @print
@sk:    lda KW,y
        iny
        cmp #$80
        bcc @sk
        bcs @find
@print: lda KW,y
        bmi @last
        sty xs
        jsr OUTDO
        ldy xs
        iny
        bne @print
@last:  and #$7F
        rts

; ============================================================================
; Statements: A = the keyword's number
; ============================================================================
x_stmt: cmp #11                 ; version 2's statements: 11..17
        bcc @v1
        cmp #18
        bcs @syn2
        sec                     ; (the CMP left C clear)
        sbc #11
        asl
        tax
        lda st_tab2+1,x
        pha
        lda st_tab2,x
        pha
        jmp CHRGET
@syn2:  jmp SYNERR
@v1:    cmp #KW_SAMPLE
        bne @old
        lda #>(s_sample - 1)
        pha
        lda #<(s_sample - 1)
        pha
        jmp CHRGET
@old:   cmp #NSTMT + 1
        bcs @syn
        asl
        tax
        lda st_tab-1,x          ; (number x 2 - 2 .. -1)
        pha
        lda st_tab-2,x
        pha
        jmp CHRGET              ; on to the first argument; then "return" into it
@syn:   jmp SYNERR
st_tab: .word s_graphics-1, s_cls-1, s_color-1, s_plot-1, s_line-1, s_box-1, s_fill-1, s_circle-1

s_graphics:
        jsr GETBYT              ; -> X
        txa
        beq @a
        lda #1
@a:     ldx #<e_init
        ldy #>e_init
        jmp ecall_a

s_cls:  lda #0                  ; CLS: color 0 (see-through) unless one is given
        sta E_C
        jsr CHRGOT
        beq @go
        jsr GETBYT
        stx E_C
@go:    lda #<e_cls
        ldy #>e_cls
        jmp ecall

s_color:
        jsr GETBYT
        stx gcol
        rts

s_plot: jsr xy0
        jsr color
        lda #<e_plot
        ldy #>e_plot
        jmp ecall

s_line: jsr xy0
        jsr CHKCOM
        jsr xy1
        jsr color
        lda #<e_line
        ldy #>e_line
        jmp ecall

s_box:  jsr xy0
        jsr CHKCOM
        jsr xy1
        jsr color
        lda #<e_box
        ldy #>e_box
        jmp ecall

s_fill: jsr xy0
        jsr CHKCOM
        jsr xy1
        jsr color
        lda #<e_fill
        ldy #>e_fill
        jmp ecall

s_circle:
        jsr xy0
        jsr CHKCOM
        jsr getint
        sta E_R
        sty E_R+1
        jsr color
        lda #<e_circle
        ldy #>e_circle
        jmp ecall

st_tab2: .word s_sprite-1, s_sprdef-1, s_vsync-1, s_sound-1, s_volume-1, s_locate-1, s_palette-1

; SPRITE n,x,y[,image[,palette]]  /  SPRITE n: hide it
s_sprite:
        jsr GETBYT
        stx sp_n
        jsr CHRGOT
        bne @show
        lda sp_n
        ora #$80
        jmp @call
@show:  lda sp_n                ; (image: the sprite's own number unless given)
        sta E_C
        lda #0
        sta E_R
        jsr CHKCOM
        jsr xy0
        jsr CHRGOT
        beq @go
        jsr CHKCOM
        jsr GETBYT
        stx E_C
        jsr CHRGOT
        beq @go
        jsr CHKCOM
        jsr GETBYT
        stx E_R
@go:    lda sp_n
@call:  ldx #<e_sprite
        ldy #>e_sprite
        jmp ecall_a

; SPRDEF image,row,"16 characters"
s_sprdef:
        jsr GETBYT
        stx sp_n
        jsr CHKCOM
        jsr GETBYT
        stx sd_row
        jsr CHKCOM
        jsr FRMEVL
        jsr FRESTR              ; A = length, X/Y = where
        stx INDEX
        sty INDEX+1
        tax
        ldy #0
@cp:    lda #'.'                ; (short: the rest see-through)
        cpy #0
        dex
        bmi @pad
        lda (INDEX),y
@pad:   sta sd_buf,y
        iny
        cpy #16
        bne @cp
        lda #<sd_buf
        sta E_X1
        lda #>sd_buf
        sta E_X1+1
        lda sp_n
        ldx #<sprdef_go
        ldy #>sprdef_go
        jmp ecall_a
sprdef_go:
        ldx sd_row
        jmp e_sprdef

s_vsync:
        jmp e_vsync             ; (no zero page: no need to put BASIC's aside)

; SOUND voice,note,wave[,length]
s_sound:
        jsr GETBYT
        stx sn_v
        jsr CHKCOM
        jsr GETBYT
        stx sn_n
        jsr CHKCOM
        jsr GETBYT
        stx sn_w
        lda #8
        sta E_C
        jsr CHRGOT
        beq @go
        jsr CHKCOM
        jsr GETBYT
        stx E_C
@go:    lda #<sound_go
        ldy #>sound_go
        jmp ecall
sound_go:
        ldx sn_n
        ldy sn_w
        lda sn_v
        jmp e_sound

s_volume:
        jsr GETBYT
        txa
        and #15
        sta sm_vol
        sta SID+$18
        rts

; LOCATE row,col: the kernel's cursor
s_locate:
        jsr GETBYT
        cpx #30
        bcs @iq
        stx scr_row
        stx VID_CURSOR_Y
        jsr CHKCOM
        jsr GETBYT
        cpx scr_cols
        bcs @iq
        stx scr_col
        stx VID_CURSOR_X
        rts
@iq:    jmp IQERR

; PALETTE n,r,g,b
s_palette:
        jsr GETBYT
        stx sp_n
        jsr CHKCOM
        jsr GETBYT
        stx sn_v                ; red
        jsr CHKCOM
        jsr GETBYT
        txa
        and #15
        asl
        asl
        asl
        asl
        sta sn_n                ; green
        jsr CHKCOM
        jsr GETBYT
        txa
        and #15
        ora sn_n
        sta sn_n                ; green, blue
        lda sp_n                ; video address $1F000 + n x 2
        asl
        sta VID_ADDR_L
        lda #0
        rol
        ora #>(VRAM_PALETTE & $FFFF)
        sta VID_ADDR_M
        lda #VID_INCR_1 | ^VRAM_PALETTE
        sta VID_ADDR_H
        lda sn_n
        sta VID_DATA
        lda sn_v
        and #15
        sta VID_DATA
        rts

; SAMPLE "FILE",bank: load it there; SAMPLE bank: play (0: stop)
s_sample:
        cmp #'"'
        beq @load
        jsr GETBYT
        txa
        ldx #<e_sample
        ldy #>e_sample
        jmp ecall_a
@load:  jsr FRMEVL              ; the name: a string
        jsr FRESTR              ; A = its length, X/Y = where
        stx INDEX
        sty INDEX+1
        cmp #47
        bcc @len
        lda #47
@len:   tay
        lda #0
        sta pathb,y             ; (0-terminated, for the DOS)
@cp:    dey
        bmi @num
        lda (INDEX),y
        sta pathb,y
        jmp @cp
@num:   jsr CHKCOM
        jsr GETBYT              ; the bank
        txa
        beq @iq
        stx bl_bank
        lda #<pathb
        sta bl_path
        lda #>pathb
        sta bl_path+1
        lda #<bload_go
        ldy #>bload_go
        jsr ecall
        bcs @err
        rts
@err:   jmp dos_error           ; (A = the DOS's error code: ?FILE NOT FOUND ERROR ...)
@iq:    jmp IQERR

; x, y -> E_X0, E_Y0 (signed 16-bit each)
xy0:    jsr getint
        sta E_X0
        sty E_X0+1
        jsr CHKCOM
        jsr getint
        sta E_Y0
        sty E_Y0+1
        rts
xy1:    jsr getint
        sta E_X1
        sty E_X1+1
        jsr CHKCOM
        jsr getint
        sta E_Y1
        sty E_Y1+1
        rts

; an expression -> A low, Y high (-32768..32767, else ILLEGAL QUANTITY)
getint: jsr FRMNUM
        jsr AYINT
        lda FAC_LAST
        ldy FAC_LAST-1
        rts

; [,c] -> E_C (else the COLOR)
color:  lda gcol
        sta E_C
        jsr CHRGOT
        beq @r
        jsr CHKCOM
        jsr GETBYT
        stx E_C
@r:     rts

; Call the engine routine at Y:A (ecall_a: A for it in A, the routine in Y:X).
; BASIC's variables fill the zero page: the engine's $80-$9F is put aside in the
; kernel's ZP_SAVE first and brought back after.
ecall:  sta ejmp+1
        sty ejmp+2
        lda #0
        beq ecall2
ecall_a:
        stx ejmp+1
        sty ejmp+2
ecall2: sta ea
        ldx #31
@s:     lda $80,x
        sta ZP_SAVE,x
        dex
        bpl @s
        lda ea
ejmp:   jsr $FFFF
        sta ea                  ; (the routine's A and C, back to the caller)
        ldx #31
@r:     lda ZP_SAVE,x
        sta $80,x
        dex
        bpl @r
        lda ea
        rts

; ============================================================================
; Functions: TXTPTR is on the escape
; ============================================================================
x_func: jsr CHRGET              ; the number
        cmp #18
        bne @f1
        jmp f_hit
@f1:    cmp #19
        bne @f2
        jmp f_joy
@f2:    cmp #20
        bne @f3
        jmp f_key
@f3:    cmp #9
        bne @syn
        jsr CHRGET              ; PAD(n)
        jsr PARCHK              ; ( expression )
        jsr AYINT
        lda FAC_LAST            ; n = 1 or 2
        cmp #1
        beq @p1
        cmp #2
        bne @iq
        ldy PAD2
        lda PAD2H
        jmp GIVAYF              ; (A high, Y low) -> FAC
@p1:    ldy PAD1
        lda PAD1H
        jmp GIVAYF
@iq:    jmp IQERR
@syn:   jmp SYNERR

; HIT(a,b)
f_hit:  jsr CHRGET
        cmp #'('
        bne @syn
        jsr CHRGET
        jsr GETBYT
        stx sp_n
        jsr CHKCOM
        jsr GETBYT
        stx sn_n
        jsr CHRGOT
        cmp #')'
        bne @syn
        jsr CHRGET
        lda sp_n
        ldx #<hit_go
        ldy #>hit_go
        jsr ecall_a
        tay
        lda #0
        jmp GIVAYF
@syn:   jmp SYNERR
hit_go: ldx sn_n
        jmp e_hit

; JOY(n)
f_joy:  jsr CHRGET
        jsr PARCHK
        jsr AYINT
        lda FAC_LAST
        ldx #<e_joy
        ldy #>e_joy
        jsr ecall_a
        tay
        lda #0
        jmp GIVAYF

; KEY(code)
f_key:  jsr CHRGET
        jsr PARCHK
        jsr AYINT
        lda FAC_LAST            ; its byte in KBD_KEYS and its bit
        lsr
        lsr
        lsr
        tax
        lda FAC_LAST
        and #7
        tay
        lda #1
@b:     dey
        bmi @t
        asl
        bne @b
@t:     and KBD_KEYS,x
        beq @n
        lda #1
@n:     tay
        lda #0
        jmp GIVAYF

; ---- Variables ------------------------------------------------------------------
xs:     .byte 0
xn:     .byte 0
ea:     .byte 0
gcol:   .byte 1
pathb:  .res 48
sp_n:   .byte 0
sd_row: .byte 0
sd_buf: .res 16
sn_v:   .byte 0
sn_n:   .byte 0
sn_w:   .byte 0

; ---- The core engine at $8000 (its rules unchanged; gbasic.cfg puts it there) ----------
.segment "ENGINE"
.include "engine.s"

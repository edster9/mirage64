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
TOP     = $7FFD                 ; BASIC's memory ends here now

.segment "LOADADDR"
        .word TOP
.segment "CODE"
        jmp install             ; ($7FFD)
.include "engine.s"             ; ($8000: the core engine, its rules unchanged)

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
t_hello: .byte 13, 10, "GRAPHICS BASIC V1", 13, 10, 0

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
x_stmt: cmp #KW_SAMPLE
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
        cmp #9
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

; ---- Variables ------------------------------------------------------------------
xs:     .byte 0
xn:     .byte 0
ea:     .byte 0
gcol:   .byte 1
pathb:  .res 48

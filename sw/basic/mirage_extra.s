; ============================================================================
; Mirage 64 BASIC — machine-specific routines (sw/basic/mirage_extra.s)
; ============================================================================
; Included by the (patched) extra.s, in BASIC's EXTRA segment. This is the glue
; between Microsoft's code and our kernel: BASIC calls these names, and they
; call the kernel through its jump table (fixed addresses, see mirage64.inc).
; ============================================================================

.include "mirage64.inc"

; ---- Build-time checks of the zero-page layout (see defines_mirage.s) ----------
.assert Z14 < ZP_START4, error, "BASIC zero page: group 3 runs into group 4 (raise ZP_START4)"
.assert INPUTBUFFER + $47 < ZP_START3, error, "BASIC zero page: input buffer runs into group 3"
.assert RNDSEED + BYTES_FP <= $E0, error, "BASIC zero page runs into the kernel's ($E0-$FF)"

; Print a character: BASIC's OUTDO calls MONCOUT. Our CHROUT keeps A, X and Y.
MONCOUT := K_CHROUT

; ----------------------------------------------------------------------------
; MONRDKEY: used by GET. Like the C64: if a key is waiting return it,
; otherwise return 0 at once, which makes GET give an empty string "".
; (Typed lines don't come through here; see INLIN in the patched inline.s.)
; ----------------------------------------------------------------------------
MONRDKEY:
        jsr     K_CHKIN
        bcs     @got
        lda     #0
@got:   rts

; ----------------------------------------------------------------------------
; SYS address: call machine code. Its RTS comes back to BASIC.
;   SYS 65522  enters the monitor ($FFF2, K_MONITOR)
; ----------------------------------------------------------------------------
SYS:
        jsr     FRMNUM          ; evaluate the expression after SYS
        jsr     GETADR          ; -> a 16-bit address in LINNUM
        jmp     (LINNUM)

; ----------------------------------------------------------------------------
; Phase 16: HOOKS FOR EXTENSIONS (the graphics BASIC). Four places in Microsoft's
; code (the patch) come here, and from here through RAM vectors that an
; extension points at its own routines (XVEC_*, mirage64.inc). An extension
; keyword is stored as two bytes: TOKEN_ESC, then its number (1..57, not 58).
;   XVEC_TOKEN  typing: X = the word's first character in the input line.
;               Return C = 1, A = the keyword's number, X = its last character;
;               or C = 0: not one of yours
;   XVEC_LIST   LIST: A = the number. Print the name but its last character (OUTDO),
;               return that character in A
;   XVEC_STMT   a statement: A = the number (CHRGET has just read it)
;   XVEC_FUNC   in an expression: TXTPTR is on the escape; read the number with
;               CHRGET, the argument(s), leave the value in FAC
; Cold start puts the "no extension" defaults back (games leave through it).
; ----------------------------------------------------------------------------
XHOOK_INIT:
        ldx     #7
@v:     lda     xhook_none,x
        sta     XVEC_TOKEN,x
        dex
        bpl     @v
        rts
xhook_none:
        .word   xtok_none, xlist_none, SYNERR, SYNERR
xtok_none:
        clc
        rts
xlist_none:
        lda     #'?'
        rts

XTOKEN: ldx     TXTPTR          ; (the word's start)
        jsr     @call
        bcc     @plain
        pha                     ; an extension's keyword: the escape, then its number
        ldy     STRNG2
        iny
        lda     #TOKEN_ESC
        sta     INPUTBUFFER-5,y
        sty     STRNG2
        pla
        jmp     L24AA
@plain: ldx     TXTPTR
        lda     INPUTBUFFERX,x  ; (what the original did: store the character)
        jmp     L24AA
@call:  jmp     (XVEC_TOKEN)

XLIST:  iny
        lda     (LOWTRX),y      ; the number
        sty     FORPNT
        jsr     @call
        jmp     L25CA           ; (prints the last character, carries on)
@call:  jmp     (XVEC_LIST)

XSTMT:  jmp     (XVEC_STMT)
XFUNC:  jmp     (XVEC_FUNC)

; LOAD, SAVE and the other SD card commands: mirage_dos.s (in the kernel ROM).
.include "mirage_dos.s"

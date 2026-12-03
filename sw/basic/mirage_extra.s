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
; LOAD / SAVE: no storage yet (the SD card arrives in Phase 8).
; ----------------------------------------------------------------------------
LOAD:
SAVE:
        lda     #<QT_NO_STORAGE
        ldy     #>QT_NO_STORAGE
        jmp     STROUT

QT_NO_STORAGE:
        .byte   "NO STORAGE YET", CR, LF, 0

; ============================================================================
; Mirage 64 BASIC — the SD card commands (sw/basic/mirage_dos.s)
; ============================================================================
; Included at the end of mirage_extra.s. The code sits in the kernel ROM
; (segment BASEXT): the BASIC ROM is full. Each command takes its arguments
; with BASIC's own routines and calls the kernel's DOS (jump table, see
; mirage64.inc).
;
;   LOAD "NAME"            a BASIC program (NAME.PRG, else NAME.BAS)
;   LOAD "NAME.PRG"        a .PRG: BASIC goes into the program area; machine code
;                          to its own address (start it with SYS)
;   LOAD "FILE",ADDR       to ADDR: a .PRG without its address bytes, any other file raw
;   LOAD "NAME.BAS"        a text listing: NEW, then BASIC reads it line by line
;   RUN "NAME"             LOAD it and start it (BASIC: RUN; machine code: jump to it)
;   SAVE "NAME"            the BASIC program, tokenized: NAME.PRG
;   SAVE "NAME.BAS"        the BASIC program as text (a listing)
;   SAVE "NAME",START,END  memory START..END-1 as a .PRG
;   DIR ["PATH"]           list a directory, and the free space
;   CD "PATH"              change directory ("/" the root, ".." up); CD alone: the root
;   MKDIR "NAME"  DEL "NAME"  REN "OLD","NEW"
;
; Errors are BASIC errors: ?FILE NOT FOUND ERROR (IN line).
; ============================================================================

.import redir_in, redir_out, run_after, path, out_bol, dos_out_close

.segment "KBSS"
bx_how:   .res 1                ; LOAD: 0 own address, 1 .PRG to ADDR, 2 raw to ADDR
bx_len:   .res 1
bx_save:  .res 2                ; GOSTROUT's address while SAVE "X.BAS" lists
bx_new:   .res 13               ; REN's new name
bx_num:   .res 4                ; print_u32
bx_digits: .res 10

.segment "BASEXT"

; ---- The string argument -> path (0-terminated) -----------------------------
get_name:
        jsr     FRMEVL
        jsr     FRESTR          ; A = length, X/Y = where
        stx     INDEX
        sty     INDEX+1
        cmp     #47
        bcc     @ok
        lda     #47
@ok:    sta     bx_len
        ldy     #0
@c:     cpy     bx_len
        beq     @end
        lda     (INDEX),y
        sta     path,y
        iny
        bne     @c
@end:   lda     #0
        sta     path,y
        rts

; C = 1 if the last name in path has an extension (a '.' after the last '/')
has_ext:
        ldy     bx_len
@b:     dey
        bmi     @no
        lda     path,y
        cmp     #'/'
        beq     @no
        cmp     #'.'
        bne     @b
        sec
        rts
@no:    clc
        rts

; Append ".PRG" / ".BAS" (or replace the 3 letters after the dot)
add_prg:
        ldx     #0
        beq     add_ext
add_bas:
        ldx     #4
add_ext:
        jsr     has_ext         ; (keeps X)
        ldy     bx_len
        bcc     @dot
        dey                     ; (an extension already: overwrite its 3 letters)
        dey
        dey
        dey
@dot:   lda     ext_names,x
        sta     path,y
        inx
        iny
        txa
        and     #3
        bne     @dot
        lda     #0
        sta     path,y
        sty     bx_len
        rts
ext_names:
        .byte   ".PRG.BAS"

; Z = 1 if the extension is BAS or TXT (a text listing)
is_text:
        ldy     bx_len
        lda     path-3,y
        cmp     #'B'
        bne     @txt
        lda     path-2,y
        cmp     #'A'
        bne     @r
        lda     path-1,y
        cmp     #'S'
@r:     rts
@txt:   cmp     #'T'
        bne     @r
        lda     path-2,y
        cmp     #'X'
        bne     @r
        lda     path-1,y
        cmp     #'T'
        rts

; A = DOS error code -> ?MESSAGE ERROR (IN line), back to READY.
dos_error:
        pha
        lda     #0
        sta     redir_in
        sta     redir_out
        jsr     CRDO
        jsr     OUTQUES
        pla
        jsr     K_ERRMSG        ; A/X = the message
        pha
        txa
        tay
        pla
        jsr     STROUT
        jsr     STKINI
        lda     #<QT_ERROR
        ldy     #>QT_ERROR
        jmp     PRINT_ERROR_LINNUM

; ---- Load the file named in path. -> C = 0: a BASIC program (ready to run);
;      C = 1: machine code/data (DOS_ADDR..DOS_END). Text files: NEW + redirect,
;      and never return (READY. reads the lines).
load_file:
        jsr     has_ext
        bcs     @named
        jsr     add_prg         ; no extension: NAME.PRG ...
        lda     #<path
        ldx     #>path
        ldy     bx_how
        jsr     K_LOAD
        bcc     @loaded
        cmp     #ERR_NOTFOUND   ; ... else NAME.BAS
        bne     @err
        jsr     add_bas
        jmp     @text
@named: jsr     is_text
        beq     @text
        lda     bx_how          ; LOAD "X",ADDR: .PRG -> 1, anything else raw -> 2
        beq     @load
        ldy     bx_len
        lda     path-1,y
        cmp     #'G'
        beq     @load
        lda     #2
        sta     bx_how
@load:  lda     #<path
        ldx     #>path
        ldy     bx_how
        jsr     K_LOAD
        bcs     @err
@loaded:
        lda     bx_how          ; at BASIC's program start? then it's a BASIC program
        bne     @mc
        lda     DOS_ADDR
        cmp     TXTTAB
        bne     @mc
        lda     DOS_ADDR+1
        cmp     TXTTAB+1
        bne     @mc
        lda     DOS_END         ; the program ends here; re-link its lines
        sta     VARTAB
        lda     DOS_END+1
        sta     VARTAB+1
        jsr     LE33D
        clc
        rts
@mc:    sec
        rts
@err:   jmp     dos_error
@text:  lda     #<path          ; a listing: open it ...
        ldx     #>path
        ldy     #0
        jsr     K_OPEN
        bcs     @err
        jsr     SCRTCH          ; ... NEW ...
        lda     #$80            ; ... and BASIC's next lines come from the file
        sta     redir_in
        jmp     RESTART

; ---- LOAD -------------------------------------------------------------------
LOAD:
        jsr     get_name
        lda     #0
        sta     bx_how
        jsr     CHRGOT
        beq     @go
        jsr     CHKCOM          ; ,ADDR
        jsr     FRMNUM
        jsr     GETADR
        lda     LINNUM
        sta     DOS_ADDR
        lda     LINNUM+1
        sta     DOS_ADDR+1
        inc     bx_how
@go:    jsr     load_file
        bcs     @mc
        jsr     SETPTRS         ; a BASIC program: clear the variables, READY.
        jmp     RESTART
@mc:    lda     #<QT_LOADED     ; machine code: say where it went
        ldy     #>QT_LOADED
        jsr     STROUT
        lda     DOS_ADDR+1
        jsr     K_PRBYTE
        lda     DOS_ADDR
        jsr     K_PRBYTE
        lda     #'-'
        jsr     K_CHROUT
        lda     #'$'
        jsr     K_CHROUT
        lda     DOS_END+1
        jsr     K_PRBYTE
        lda     DOS_END
        jsr     K_PRBYTE
        jmp     CRDO

QT_LOADED:
        .byte   "LOADED $", 0

; ---- RUN "NAME" ---------------------------------------------------------------
RUN_FILE:
        jsr     get_name
        lda     #0
        sta     bx_how
        lda     #$80            ; (a listing: RUN it when it has been read)
        sta     run_after
        jsr     load_file
        lda     #0
        sta     run_after
        bcs     @mc
        jmp     SETPTRS         ; a BASIC program: RUN (like RUN without a line number)
@mc:    jmp     (DOS_ADDR)      ; machine code: start it (its RTS comes back to BASIC)

; ---- SAVE ---------------------------------------------------------------------
SAVE:
        jsr     get_name
        jsr     CHRGOT
        beq     @basic
        jsr     CHKCOM          ; SAVE "NAME",START,END
        jsr     FRMNUM
        jsr     GETADR
        lda     LINNUM
        sta     DOS_ADDR
        lda     LINNUM+1
        sta     DOS_ADDR+1
        jsr     CHKCOM
        jsr     FRMNUM
        jsr     GETADR
        lda     LINNUM
        sta     DOS_END
        lda     LINNUM+1
        sta     DOS_END+1
        jmp     @prg
@basic: jsr     has_ext
        bcc     @tok
        jsr     is_text
        beq     @text
        bne     @prog
@tok:   jsr     add_prg
@prog:  lda     TXTTAB          ; the program, tokenized
        sta     DOS_ADDR
        lda     TXTTAB+1
        sta     DOS_ADDR+1
        lda     VARTAB
        sta     DOS_END
        lda     VARTAB+1
        sta     DOS_END+1
        jmp     @save
@prg:   jsr     has_ext
        bcs     @save
        jsr     add_prg
@save:  lda     #<path
        ldx     #>path
        jsr     K_SAVE
        bcs     @err
        rts
@err:   jmp     dos_error
@text:  lda     #<path          ; a listing: LIST into the file
        ldx     #>path
        ldy     #1
        jsr     K_OPEN
        bcs     @err
        lda     #2
        sta     out_bol
        lda     #$80
        sta     redir_out
        lda     GOSTROUT+1      ; LIST ends with READY. through GOSTROUT: catch it there
        sta     bx_save
        lda     GOSTROUT+2
        sta     bx_save+1
        lda     #<save_done
        sta     GOSTROUT+1
        lda     #>save_done
        sta     GOSTROUT+2
        jsr     CHRGOT
        jmp     LIST

; LIST is done (READY. is about to be printed): close the file first.
save_done:
        pha
        tya
        pha
        lda     bx_save
        sta     GOSTROUT+1
        lda     bx_save+1
        sta     GOSTROUT+2
        jsr     dos_out_close
        pla
        tay
        pla
        jmp     STROUT

; ---- DIR ["PATH"] -------------------------------------------------------------
BX_DIR:
        bne     @arg
        lda     #0
        sta     path
        beq     @open
@arg:   jsr     get_name
@open:  lda     #<path
        ldx     #>path
        jsr     K_DIROPEN
        bcs     @err
@next:  jsr     ISCNTC
        jsr     K_DIRNEXT
        bcs     @end
        lda     #<DOS_NAME
        ldx     #>DOS_NAME
        jsr     K_PUTS
        ldx     #0              ; pad to column 14
@len:   lda     DOS_NAME,x
        beq     @pad
        inx
        bne     @len
@pad:   lda     #' '
        jsr     K_CHROUT
        inx
        cpx     #14
        bcc     @pad
        lda     DOS_ATTR
        and     #$10
        beq     @size
        lda     #<QT_DIR
        ldy     #>QT_DIR
        jsr     STROUT
        jmp     @nl
@size:  ldx     #3
@s:     lda     DOS_SIZE,x
        sta     bx_num,x
        dex
        bpl     @s
        jsr     print_u32
@nl:    jsr     CRDO
        jmp     @next
@end:   ldx     #3              ; at the end, DOS_SIZE = KB free
@f:     lda     DOS_SIZE,x
        sta     bx_num,x
        dex
        bpl     @f
        jsr     print_u32
        lda     #<QT_FREE
        ldy     #>QT_FREE
        jmp     STROUT
@err:   jmp     dos_error

QT_DIR:
        .byte   "<DIR>", 0
QT_FREE:
        .byte   " KB FREE", CR, LF, 0

; Print the 32-bit number in bx_num (decimal).
print_u32:
        ldx     #0              ; digits, least significant first
@div:   lda     #0              ; bx_num /= 10, A = the remainder
        ldy     #32
@bit:   asl     bx_num
        rol     bx_num+1
        rol     bx_num+2
        rol     bx_num+3
        rol
        cmp     #10
        bcc     @lt
        sbc     #10
        inc     bx_num
@lt:    dey
        bne     @bit
        sta     bx_digits,x
        inx
        lda     bx_num
        ora     bx_num+1
        ora     bx_num+2
        ora     bx_num+3
        bne     @div
@out:   dex
        lda     bx_digits,x
        ora     #'0'
        jsr     K_CHROUT
        txa
        bne     @out
        rts

; ---- CD / MKDIR / DEL / REN --------------------------------------------------
BX_CD:
        bne     @arg
        lda     #'/'            ; CD alone: the root
        sta     path
        lda     #0
        sta     path+1
        beq     @go
@arg:   jsr     get_name
@go:    lda     #<path
        ldx     #>path
        jsr     K_CHDIR
        bcs     dir_err
        rts
dir_err:
        jmp     dos_error

BX_MKDIR:
        jsr     get_name
        lda     #<path
        ldx     #>path
        jsr     K_MKDIR
        bcs     dir_err
        rts

BX_DEL:
        jsr     get_name
        lda     #<path
        ldx     #>path
        jsr     K_DELETE
        bcs     dir_err
        rts

BX_REN:
        jsr     get_name        ; REN "OLD","NEW": the old one (a path) into path ...
        jsr     CHKCOM
        jsr     FRMEVL          ; ... the new one (just a name) into bx_new
        jsr     FRESTR
        stx     INDEX
        sty     INDEX+1
        cmp     #12
        bcc     @ok
        lda     #12
@ok:    sta     bx_len
        ldy     #0
@c:     cpy     bx_len
        beq     @end
        lda     (INDEX),y
        sta     bx_new,y
        iny
        bne     @c
@end:   lda     #0
        sta     bx_new,y
        lda     #<bx_new
        sta     DOS_ARG
        lda     #>bx_new
        sta     DOS_ARG+1
        lda     #<path
        ldx     #>path
        jsr     K_RENAME
        bcs     dir_err
        rts

.segment "EXTRA"                ; (back to where mirage_extra.s was)

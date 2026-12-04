; ============================================================================
; Mirage 64 — a Z-machine: Infocom's games on the Mirage 64 (sw/zmachine/zmachine.s)
; ============================================================================
;   RUN "ZORK"          then 1, 2 or 3: Zork I, II or III (/ZORK/ZORK1.Z3 ...)
;
; Infocom wrote its games for a VIRTUAL computer, the Z-machine (1979): one
; story file, and a small interpreter for each real computer. This is ours, for
; version 3 (the version of Zork I-III and most Infocom games of the early
; 80s), written from "The Z-Machine Standards Document" 1.1.
;
; What the Z-machine has, and where it lives here:
;   memory      the story file, up to 128 KB: in the BANKED RAM (banks 1..16,
;               8 KB each, seen at $A000-$BFFF). Bytes below the header's "static
;               base" are the game's variables (objects, globals): they change.
;   stack       16-bit words: $4000-$7FFF. Routine calls keep their frames here.
;   PC          the next instruction: a bank and a pointer into the window.
;   I/O         text out (word-wrapped, through the kernel: screen + serial),
;               a status line on the screen's top row, lines in (K_RDLINE),
;               SAVE / RESTORE on the SD card.
;
; The CPU runs at 25 MHz while the game runs (SPEED 3).
; Tests: sim/test/zork_test.cpp plays the same commands here and on a
; reference Z-machine in C++ (sim/tools/zref.h): the text must be identical.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

; ---- Memory ----------------------------------------------------------------
ZSTACK    = $4000               ; the Z-machine's stack ($4000-$7FFF)
ZSTACK_END = $8000
WORDBUF   = $0600               ; output: the word being collected (for word wrap)
LINEBUF   = $0680               ; input: the line typed
STATUSBUF = $0700               ; the status line's 80 characters
NAMEBUF   = $0760               ; SAVE / RESTORE: the file name
ZSEED     = $07F0               ; (2) tests: a fixed random seed, if not 0
ZTEST     = $07F2               ; tests: bit 0 = no [MORE] prompts
PRISTINE  = 17                  ; banks 17, 18: the dynamic memory as loaded (RESTART)
WIDTH     = 79                  ; text width (the 80th column would make the kernel wrap)
TEXTROWS  = 28                  ; lines of text between [MORE] prompts
STATUS_COLOR = $E6              ; the status line: blue on light blue (reversed)

; ---- Zero page (BASIC's: free while the game runs) --------------------------
pc_bank   = $02                 ; the Z-machine's PC: bank ...
pc_ptr    = $03                 ; (2) ... and pointer into the window
za        = $05                 ; (3) a Z-address: low, middle, high (bit 16)
mptr      = $08                 ; (2) za in the window ...
mbank     = $0A                 ; ... and its bank
opcount   = $0B                 ; operands of this instruction
ops_lo    = $0C                 ; (4)
ops_hi    = $10                 ; (4)
opcode    = $14
res       = $15                 ; (2) a result: low, high
t0        = $17                 ; temporaries
t1        = $18
t2        = $19
t3        = $1A
t4        = $1B
t5        = $1C
zsp       = $1D                 ; (2) the stack: the next free byte
fp        = $1F                 ; (2) the current routine's first local
nlocals   = $21
alpha     = $22                 ; text: alphabet (0, 1, 2) for the next z-char
abbr      = $23                 ; text: abbreviation pending (1..3) or 0
esc       = $24                 ; text: ZSCII escape: 0 none, 2 want high, 1 want low
esc_hi    = $25
zsrc      = $26                 ; text: 0 = words from the PC, 1 = from za
zword     = $27                 ; (2) the z-string word being decoded
zend      = $29                 ; the last word of the string seen
col       = $2A                 ; output: the column
wlen      = $2B                 ; output: characters in WORDBUF
lines     = $2C                 ; output: lines since the last input ([MORE])
to_status = $2D                 ; output: $FF = into STATUSBUF (the status line)
st_col    = $2E                 ; ... its column
stream3   = $2F                 ; output stream 3 (into a table): 0 off, else on
s3_addr   = $30                 ; (3) where the next character goes
s3_table  = $33                 ; (2) the table (its first word counts the characters)
s3_count  = $35                 ; (2)
h_globals = $37                 ; (2) header: global variables
h_objects = $39                 ; (2) object table
h_dict    = $3B                 ; (2) dictionary
h_abbr    = $3D                 ; (2) abbreviations
h_static  = $3F                 ; (2) static memory base (= dynamic memory size)
h_flags1  = $41
rng       = $42                 ; (2) the random generator
sv_za     = $44                 ; (3) text: za saved around an abbreviation
sv_src    = $47
sv_word   = $48                 ; (2)
sv_end    = $4A
ptr1      = $4B                 ; (2)
ptr2      = $4D                 ; (2)
store_v   = $4F                 ; a call's store variable
old_speed = $50
story_no  = $51                 ; '1'..'3'
neg       = $52                 ; arithmetic: the result's sign
a16       = $53                 ; (2) arithmetic operands
b16       = $55                 ; (2)
q16       = $57                 ; (2) quotient
r16       = $59                 ; (2) remainder
dict_n    = $5B                 ; (2) tokenizing: entries left
dict_len  = $5D                 ; entry length
enc       = $5E                 ; (6) an encoded word (6 z-chars -> 4 bytes)
text_addr = $64                 ; (2) sread: the text buffer
parse_addr = $66                ; (2) sread: the parse buffer
wstart    = $68                 ; tokenizing: where the word starts in the line
wcount    = $69                 ; tokenizing: words found
maxwords  = $6A
llen      = $6B                 ; the line's length

.segment "LOADADDR"
        .word start

.segment "CODE"
; ============================================================================
; Start: choose a story, load it into the banked RAM, run it
; ============================================================================
start:  cld
        lda SPEED
        sta old_speed
        lda #3                  ; 25 MHz
        sta SPEED
        lda #$80                ; K_RDLINE: keep lowercase letters as typed
        sta RL_MODE
        lda #<t_banner
        ldx #>t_banner
        jsr K_PUTS
@ask:   jsr K_CHKIN             ; a key: 1, 2, 3 (or Q)
        bcc @ask
        cmp #'1'
        bcc @nope
        cmp #'4'
        bcc @got
@nope:  and #$DF
        cmp #'Q'
        bne @ask
        jmp leave_quiet
@got:   sta story_no
        sta t_path_n
        jsr K_CRLF
        jsr load_story
        bcc @run
        lda #<t_noload
        ldx #>t_noload
        jsr K_PUTS
        jmp leave_quiet
@run:   jsr seed_rng
        lda #FF                 ; a clear screen; the text starts on row 1
        jsr K_CHROUT
        lda #LF
        jsr K_CHROUT
        jmp restart

; Load /ZORK/ZORKn.Z3 into banks 1.. -> C = 1 on an error
load_story:
        lda #<t_path
        ldx #>t_path
        ldy #0
        jsr K_OPEN
        bcc @open
        rts
@open:  lda BANK                 ; the window shows the banked RAM from now on
        ora #BANK_BASIC_OFF
        sta BANK
        lda #1
        sta mbank
        sta RAMBANK
        lda #<BANK_WINDOW
        sta mptr
        lda #>BANK_WINDOW
        sta mptr+1
        ldy #0
@byte:  jsr K_READ               ; (the DOS reads through its own buffer at $9C00)
        bcs @end
        sta (mptr),y
        inc mptr
        bne @byte
        inc mptr+1
        lda mptr+1
        cmp #$C0
        bne @byte
        lda #>BANK_WINDOW
        sta mptr+1
        inc mbank
        lda mbank
        sta RAMBANK
        cmp #PRISTINE           ; 128 KB at most
        bcc @byte
@end:   jsr K_CLOSE
        lda #0                  ; the header
        sta za
        sta za+1
        sta za+2
        jsr rd_byte             ; version
        cmp #3
        beq @v3
        sec
        rts
@v3:    jsr rd_byte
        sta h_flags1
        lda #$08                ; dictionary $08, objects $0A, globals $0C, static $0E
        jsr hdr_word
        sta h_dict+1
        stx h_dict
        lda #$0A
        jsr hdr_word
        sta h_objects+1
        stx h_objects
        lda #$0C
        jsr hdr_word
        sta h_globals+1
        stx h_globals
        lda #$0E
        jsr hdr_word
        sta h_static+1
        stx h_static
        lda #$18
        jsr hdr_word
        sta h_abbr+1
        stx h_abbr
        ; keep a copy of the dynamic memory (banks 1, 2 -> 17, 18) for RESTART
        jsr copy_dyn_out
        clc
        rts

; A = header offset -> A = high byte, X = low byte (the word there)
hdr_word:
        sta za
        lda #0
        sta za+1
        sta za+2
        jsr rd_word
        lda res+1
        ldx res
        rts

; The dynamic memory is at most 16 KB in our stories: banks 1 and 2.
copy_dyn_out:
        ldx #1
        ldy #PRISTINE
        jmp copy_2banks
copy_dyn_in:
        ldx #PRISTINE
        ldy #1
; copy banks X, X+1 -> Y, Y+1 (16 KB) through a buffer page
copy_2banks:
        stx t0
        sty t1
        lda #2
        sta t2
@bank:  lda #<BANK_WINDOW
        sta ptr1
        lda #>BANK_WINDOW
        sta ptr1+1
@page:  lda t0
        sta RAMBANK
        ldy #0
@rd:    lda (ptr1),y
        sta WORDBUF - $0600 + $0800,y   ; ($0800: a page of scratch)
        iny
        bne @rd
        lda t1
        sta RAMBANK
@wr:    lda WORDBUF - $0600 + $0800,y
        sta (ptr1),y
        iny
        bne @wr
        inc ptr1+1
        lda ptr1+1
        cmp #$C0
        bne @page
        inc t0
        inc t1
        dec t2
        bne @bank
        rts

; ============================================================================
; The Z-machine's memory: Z-address za -> bank + window pointer
; ============================================================================
za_map: lda za+1
        and #$1F
        ora #>BANK_WINDOW
        sta mptr+1
        lda za
        sta mptr
        lda za+1                ; bank = 1 + za / 8192
        lsr
        lsr
        lsr
        lsr
        lsr
        sta mbank
        lda za+2
        asl
        asl
        asl
        ora mbank
        clc
        adc #1
        sta mbank
        sta RAMBANK
        rts

za_inc: inc za
        bne @r
        inc za+1
        bne @r
        inc za+2
@r:     rts

; A = the byte at za; za += 1 (X kept)
rd_byte:
        jsr za_map
        ldy #0
        lda (mptr),y
        pha
        jsr za_inc
        pla
        rts

; res = the word at za (big-endian); za += 2
rd_word:
        jsr rd_byte
        sta res+1
        jsr rd_byte
        sta res
        rts

; the byte A -> za; za += 1
wr_byte:
        pha
        jsr za_map
        pla
        ldy #0
        sta (mptr),y
        jmp za_inc

; res -> the word at za; za += 2
wr_word:
        lda res+1
        jsr wr_byte
        lda res
        jmp wr_byte

; za = a 16-bit byte address (A low, X high)
za_set: sta za
        stx za+1
        lda #0
        sta za+2
        rts

; ---- The PC -----------------------------------------------------------------
; PC = za
pc_set: jsr za_map
        lda mbank
        sta pc_bank
        lda mptr
        sta pc_ptr
        lda mptr+1
        sta pc_ptr+1
        rts

; za = PC
pc_get: lda pc_ptr
        sta za
        lda pc_bank
        sec
        sbc #1                  ; bank - 1: the 8 KB block number
        sta t5
        lsr
        lsr
        lsr
        sta za+2
        lda t5
        asl
        asl
        asl
        asl
        asl
        sta t5
        lda pc_ptr+1
        and #$1F
        ora t5
        sta za+1
        rts

; A = the next byte at the PC (X kept)
fetch:  lda pc_bank
        sta RAMBANK
        ldy #0
        lda (pc_ptr),y
        inc pc_ptr
        bne @r
        inc pc_ptr+1
        ldy pc_ptr+1
        cpy #$C0
        bne @r
        ldy #>BANK_WINDOW
        sty pc_ptr+1
        inc pc_bank
@r:     rts

; ============================================================================
; The stack (words, low byte first)
; ============================================================================
push:   ldy #0                  ; push res
        lda res
        sta (zsp),y
        iny
        lda res+1
        sta (zsp),y
        clc
        lda zsp
        adc #2
        sta zsp
        bcc @c
        inc zsp+1
@c:     lda zsp+1
        cmp #>ZSTACK_END
        bcc @r
        lda #<t_overflow
        ldx #>t_overflow
        jmp fatal
@r:     rts

pop:    lda zsp                 ; res = pop
        sec
        sbc #2
        sta zsp
        bcs @c
        dec zsp+1
@c:     ldy #0
        lda (zsp),y
        sta res
        iny
        lda (zsp),y
        sta res+1
        rts

peek:   lda zsp                 ; res = the top word (left there)
        sec
        sbc #2
        sta ptr2
        lda zsp+1
        sbc #0
        sta ptr2+1
        ldy #0
        lda (ptr2),y
        sta res
        iny
        lda (ptr2),y
        sta res+1
        rts

poke_top:                       ; the top word = res
        lda zsp
        sec
        sbc #2
        sta ptr2
        lda zsp+1
        sbc #0
        sta ptr2+1
        ldy #0
        lda res
        sta (ptr2),y
        iny
        lda res+1
        sta (ptr2),y
        rts

; ============================================================================
; Variables: 0 = the stack, 1..15 = the routine's locals, 16..255 = globals
; ============================================================================
; A = variable -> res (0: popped)
var_get:
        cmp #0
        bne @nz
        jmp pop
@nz:    cmp #16
        bcs @glob
        jsr local_ptr
        ldy #0
        lda (ptr2),y
        sta res
        iny
        lda (ptr2),y
        sta res+1
        rts
@glob:  jsr global_za
        jmp rd_word

; A = variable, res = value (0: pushed)
var_set:
        cmp #0
        bne @nz
        jmp push
@nz:    cmp #16
        bcs @glob
        jsr local_ptr
        ldy #0
        lda res
        sta (ptr2),y
        iny
        lda res+1
        sta (ptr2),y
        rts
@glob:  jsr global_za
        jmp wr_word

; The same, but variable 0 = the top of the stack, read or written IN PLACE
; (inc, dec, store, load, pull: the standard's 6.3.4)
var_get_ip:
        cmp #0
        bne var_get
        jmp peek
var_set_ip:
        cmp #0
        bne var_set
        jmp poke_top

; local A (1..15) -> ptr2
local_ptr:
        sec
        sbc #1
        asl
        clc
        adc fp
        sta ptr2
        lda fp+1
        adc #0
        sta ptr2+1
        rts

; global A (16..255) -> za
global_za:
        sec
        sbc #16
        sta t5
        lda #0
        asl t5
        rol
        tax                     ; (high bit of 2 x n)
        lda t5
        clc
        adc h_globals
        sta za
        txa
        adc h_globals+1
        sta za+1
        lda #0
        sta za+2
        rts

; ============================================================================
; The main loop: one instruction at a time
; ============================================================================
restart:
        jsr copy_dyn_in         ; the dynamic memory as loaded
        lda #<ZSTACK
        sta zsp
        sta fp
        lda #>ZSTACK
        sta zsp+1
        sta fp+1
        lda #0
        sta nlocals
        sta col
        sta wlen
        sta lines
        sta stream3
        sta to_status
        sta alpha
        sta abbr
        sta esc
        lda #$06                ; the first instruction: the header's word at $06
        jsr hdr_word
        stx za
        sta za+1
        lda #0
        sta za+2
        jsr pc_set

step:   jsr fetch
        sta opcode
        cmp #$80
        bcs @notlong
        ; ---- long form: 2OP, operand types in bits 6 and 5 (0 small constant, 1 variable)
        lda #2
        sta opcount
        jsr fetch
        sta ops_lo
        lda #0
        sta ops_hi
        bit opcode
        bvc @l1
        lda ops_lo
        jsr var_get
        lda res
        sta ops_lo
        lda res+1
        sta ops_hi
@l1:    jsr fetch
        sta ops_lo+1
        lda #0
        sta ops_hi+1
        lda opcode
        and #$20
        beq @l2
        lda ops_lo+1
        jsr var_get
        lda res
        sta ops_lo+1
        lda res+1
        sta ops_hi+1
@l2:    lda opcode
        and #$1F
        jmp do_2op
@notlong:
        cmp #$C0
        bcs @var
        ; ---- short form: 0OP or 1OP (type in bits 5-4)
        lsr
        lsr
        lsr
        lsr
        and #3
        cmp #3
        bne @one
        lda #0
        sta opcount
        lda opcode
        and #$0F
        jmp do_0op
@one:   ldx #0
        stx opcount
        jsr operand
        lda #1
        sta opcount
        lda opcode
        and #$0F
        jmp do_1op
@var:   ; ---- variable form: a byte of 4 operand types (00 large, 01 small, 10 var, 11 none)
        jsr fetch
        sta t3
        lda #0
        sta opcount
@vt:    lda t3
        and #$C0
        cmp #$C0
        beq @vdone
        rol
        rol
        rol                     ; (the type in bits 1..0)
        and #3
        jsr operand
        inc opcount
        asl t3
        asl t3
        lda opcount
        cmp #4
        bne @vt
@vdone: lda opcode
        and #$1F
        bit opcode
        pha
        lda opcode
        and #$20
        bne @isvar
        pla
        jmp do_2op
@isvar: pla
        jmp do_var

; One operand of type A (0 large, 1 small, 2 variable) -> ops[opcount]
operand:
        ldx opcount
        cmp #1
        beq @small
        bcs @variable
        jsr fetch               ; large: 2 bytes, high first
        sta ops_hi,x
        jsr fetch
        ldx opcount
        sta ops_lo,x
        rts
@small: jsr fetch
        ldx opcount
        sta ops_lo,x
        lda #0
        sta ops_hi,x
        rts
@variable:
        jsr fetch
        jsr var_get
        ldx opcount
        lda res
        sta ops_lo,x
        lda res+1
        sta ops_hi,x
        rts

; Dispatch: A = opcode number -> its routine (tables of addresses - 1, for RTS)
do_2op: asl
        tax
        lda tbl_2op+1,x
        pha
        lda tbl_2op,x
        pha
        rts
do_1op: asl
        tax
        lda tbl_1op+1,x
        pha
        lda tbl_1op,x
        pha
        rts
do_0op: asl
        tax
        lda tbl_0op+1,x
        pha
        lda tbl_0op,x
        pha
        rts
do_var: asl
        tax
        lda tbl_var+1,x
        pha
        lda tbl_var,x
        pha
        rts

tbl_2op:
        .word bad_op-1, op_je-1, op_jl-1, op_jg-1, op_dec_chk-1, op_inc_chk-1, op_jin-1, op_test-1
        .word op_or-1, op_and-1, op_test_attr-1, op_set_attr-1, op_clear_attr-1, op_store-1, op_insert_obj-1, op_loadw-1
        .word op_loadb-1, op_get_prop-1, op_get_prop_addr-1, op_get_next_prop-1, op_add-1, op_sub-1, op_mul-1, op_div-1
        .word op_mod-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1
tbl_1op:
        .word op_jz-1, op_get_sibling-1, op_get_child-1, op_get_parent-1, op_get_prop_len-1, op_inc-1, op_dec-1, op_print_addr-1
        .word bad_op-1, op_remove_obj-1, op_print_obj-1, op_ret-1, op_jump-1, op_print_paddr-1, op_load-1, op_not-1
tbl_0op:
        .word op_rtrue-1, op_rfalse-1, op_print-1, op_print_ret-1, step-1, op_save-1, op_restore-1, op_restart-1
        .word op_ret_popped-1, op_pop-1, op_quit-1, op_new_line-1, op_show_status-1, op_verify-1, bad_op-1, bad_op-1
tbl_var:
        .word op_call-1, op_storew-1, op_storeb-1, op_put_prop-1, op_sread-1, op_print_char-1, op_print_num-1, op_random-1
        .word op_push-1, op_pull-1, step-1, step-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1
        .word bad_op-1, bad_op-1, bad_op-1, op_output_stream-1, step-1, step-1, bad_op-1, bad_op-1
        .word bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1, bad_op-1
; (VAR 10/11 split_window/set_window, 20 input_stream, 21 sound_effect, 0OP 4 nop:
;  nothing to do here: one window, one input, no sound in Zork)

bad_op: lda #<t_badop
        ldx #>t_badop
        jmp fatal

; ---- Results and branches ---------------------------------------------------
; store res into the variable named by the next byte
store_res:
        jsr fetch
        jsr var_set
        jmp step

; store A (low), X (high)
store_ax:
        sta res
        stx res+1
        jmp store_res

; Branch if C = 1 ("true"). The branch byte: bit 7 = branch on true;
; bit 6 = a 6-bit offset (else 14 bits with the next byte); 0/1 = return false/true.
branch_c:
        lda #0
        rol
        sta t4                  ; the condition: 1 or 0
        jsr fetch
        sta t3
        bit t3
        bvs @short
        and #$3F                ; 14-bit signed offset
        sta t1
        and #$20
        beq @pos
        lda t1
        ora #$C0
        sta t1
@pos:   jsr fetch
        sta t0
        jmp @have
@short: and #$3F
        sta t0
        lda #0
        sta t1
@have:  lda t3                  ; branch when bit 7 == the condition
        rol
        lda #0
        rol
        cmp t4
        beq @take
        jmp step
@take:  lda t1
        bne @jump
        lda t0
        cmp #2
        bcs @jump
        sta res                 ; offset 0: return false, 1: return true
        lda #0
        sta res+1
        jmp do_return
@jump:  jsr pc_get              ; PC += offset - 2
        lda t0
        sec
        sbc #2
        sta t0
        lda t1
        sbc #0
        sta t1
        jsr za_add_t
        jsr pc_set
        jmp step

; za += t1:t0 (signed 16 bits)
za_add_t:
        clc
        lda za
        adc t0
        sta za
        lda za+1
        adc t1
        sta za+1
        lda t1
        bmi @neg
        lda za+2
        adc #0
        jmp @s
@neg:   lda za+2
        adc #$FF
@s:     and #1
        sta za+2
        rts

; ============================================================================
; Calls and returns
; ============================================================================
op_call:
        lda ops_lo              ; routine 0: returns false at once
        ora ops_hi
        bne @go
        jsr fetch               ; (the store variable)
        sta t0
        lda #0
        sta res
        sta res+1
        lda t0
        jsr var_set
        jmp step
@go:    jsr fetch
        sta store_v
        ; the frame: [PC low, PC middle] [PC high, store variable] [old fp] [old locals count]
        jsr pc_get
        lda za
        sta res
        lda za+1
        sta res+1
        jsr push
        lda za+2
        sta res
        lda store_v
        sta res+1
        jsr push
        lda fp
        sta res
        lda fp+1
        sta res+1
        jsr push
        lda nlocals
        sta res
        lda #0
        sta res+1
        jsr push
        ; the routine: packed address x 2
        lda ops_lo
        asl
        sta za
        lda ops_hi
        rol
        sta za+1
        lda #0
        rol
        sta za+2
        jsr pc_set
        jsr fetch               ; how many locals (0..15)
        sta nlocals
        lda zsp
        sta fp
        lda zsp+1
        sta fp+1
        ldx #0
@loc:   cpx nlocals
        beq @args
        stx t2
        jsr fetch               ; each local's starting value (version 3)
        sta res+1
        jsr fetch
        sta res
        jsr push
        ldx t2
        inx
        bne @loc
@args:  ldx #1                  ; the arguments replace the first locals
@arg:   cpx opcount
        beq @done
        cpx nlocals
        beq @skip
        bcs @done
@skip:  txa
        pha
        jsr local_ptr           ; local X -> ptr2
        pla
        tax
        ldy #0
        lda ops_lo,x
        sta (ptr2),y
        iny
        lda ops_hi,x
        sta (ptr2),y
        inx
        bne @arg
@done:  jmp step

; Return res from the current routine
do_return:
        lda res
        sta a16
        lda res+1
        sta a16+1
        lda fp
        sta zsp
        lda fp+1
        sta zsp+1
        jsr pop
        lda res
        sta nlocals
        jsr pop
        lda res
        sta fp
        lda res+1
        sta fp+1
        jsr pop
        lda res
        sta za+2
        lda res+1
        sta store_v
        jsr pop
        lda res
        sta za
        lda res+1
        sta za+1
        jsr pc_set
        lda a16
        sta res
        lda a16+1
        sta res+1
        lda store_v
        jsr var_set
        jmp step

op_ret: lda ops_lo
        sta res
        lda ops_hi
        sta res+1
        jmp do_return
op_rtrue:
        lda #1
        sta res
        lda #0
        sta res+1
        jmp do_return
op_rfalse:
        lda #0
        sta res
        sta res+1
        jmp do_return
op_ret_popped:
        jsr pop
        jmp do_return

; ============================================================================
; Arithmetic, logic, comparisons (16-bit; signed where the standard says so)
; ============================================================================
op_add: clc
        lda ops_lo
        adc ops_lo+1
        tay
        lda ops_hi
        adc ops_hi+1
        tax
        tya
        jmp store_ax
op_sub: sec
        lda ops_lo
        sbc ops_lo+1
        tay
        lda ops_hi
        sbc ops_hi+1
        tax
        tya
        jmp store_ax
op_or:  lda ops_lo
        ora ops_lo+1
        tay
        lda ops_hi
        ora ops_hi+1
        tax
        tya
        jmp store_ax
op_and: lda ops_lo
        and ops_lo+1
        tay
        lda ops_hi
        and ops_hi+1
        tax
        tya
        jmp store_ax
op_not: lda ops_lo
        eor #$FF
        tay
        lda ops_hi
        eor #$FF
        tax
        tya
        jmp store_ax

op_mul: jsr ab_from_ops
        jsr mul16
        lda res
        ldx res+1
        jmp store_ax
op_div: jsr ab_from_ops
        jsr sdiv16
        lda q16
        ldx q16+1
        jmp store_ax
op_mod: jsr ab_from_ops
        jsr sdiv16
        lda r16
        ldx r16+1
        jmp store_ax

ab_from_ops:
        lda ops_lo
        sta a16
        lda ops_hi
        sta a16+1
        lda ops_lo+1
        sta b16
        lda ops_hi+1
        sta b16+1
        rts

; res = a16 x b16 (the low 16 bits: the same for signed numbers)
mul16:  lda #0
        sta res
        sta res+1
        ldx #16
@b:     asl res
        rol res+1
        asl a16
        rol a16+1
        bcc @n
        clc
        lda res
        adc b16
        sta res
        lda res+1
        adc b16+1
        sta res+1
@n:     dex
        bne @b
        rts

; a16 / b16, signed: q16 = quotient (towards 0), r16 = remainder (sign of a16)
sdiv16: lda b16
        ora b16+1
        bne @ok
        lda #<t_div0
        ldx #>t_div0
        jmp fatal
@ok:    lda a16+1
        eor b16+1
        sta neg                 ; bit 7: the quotient is negative
        lda a16+1
        sta t4                  ; bit 7: the remainder is negative
        bpl @ap
        jsr neg_a16
@ap:    lda b16+1
        bpl @bp
        sec
        lda #0
        sbc b16
        sta b16
        lda #0
        sbc b16+1
        sta b16+1
@bp:    jsr udiv16
        bit neg
        bpl @qp
        sec
        lda #0
        sbc q16
        sta q16
        lda #0
        sbc q16+1
        sta q16+1
@qp:    bit t4
        bpl @rp
        sec
        lda #0
        sbc r16
        sta r16
        lda #0
        sbc r16+1
        sta r16+1
@rp:    rts

neg_a16:
        sec
        lda #0
        sbc a16
        sta a16
        lda #0
        sbc a16+1
        sta a16+1
        rts

; a16 / b16, unsigned -> q16, r16
udiv16: lda #0
        sta r16
        sta r16+1
        lda a16
        sta q16
        lda a16+1
        sta q16+1
        ldx #16
@b:     asl q16
        rol q16+1
        rol r16
        rol r16+1
        sec
        lda r16
        sbc b16
        tay
        lda r16+1
        sbc b16+1
        bcc @n
        sta r16+1
        sty r16
        inc q16
@n:     dex
        bne @b
        rts

; Signed compare ops[0] with ops[1]: C = 1 if ops[0] < ops[1]
lt01:   lda ops_lo
        cmp ops_lo+1
        lda ops_hi
        sbc ops_hi+1
        bvc @n
        eor #$80
@n:     asl                     ; N -> C
        rts

op_je:  ldx #1                  ; ops[0] == any of the others
@c:     cpx opcount
        beq @no
        lda ops_lo
        cmp ops_lo,x
        bne @next
        lda ops_hi
        cmp ops_hi,x
        beq @yes
@next:  inx
        bne @c
@no:    clc
        jmp branch_c
@yes:   sec
        jmp branch_c
op_jl:  jsr lt01
        jmp branch_c
op_jg:  jsr swap01               ; ops[1] < ops[0]
        jsr lt01
        jmp branch_c
swap01: lda ops_lo
        ldy ops_lo+1
        sta ops_lo+1
        sty ops_lo
        lda ops_hi
        ldy ops_hi+1
        sta ops_hi+1
        sty ops_hi
        rts
op_jz:  lda ops_lo
        ora ops_hi
        bne @nz
        sec
        jmp branch_c
@nz:    clc
        jmp branch_c
op_test:                        ; (ops[0] & ops[1]) == ops[1]
        lda ops_lo
        and ops_lo+1
        cmp ops_lo+1
        bne @no
        lda ops_hi
        and ops_hi+1
        cmp ops_hi+1
        bne @no
        sec
        jmp branch_c
@no:    clc
        jmp branch_c

; inc / dec / inc_chk / dec_chk: the variable in ops_lo, in place
op_inc: jsr incdec_get
        inc res
        bne @s
        inc res+1
@s:     jmp incdec_put
op_dec: jsr incdec_get
        lda res
        bne @d
        dec res+1
@d:     dec res
        jmp incdec_put
incdec_get:
        lda ops_lo
        jmp var_get_ip
incdec_put:
        lda ops_lo
        jsr var_set_ip
        jmp step
op_inc_chk:                     ; inc, then branch if the value > ops[1]
        lda ops_lo
        jsr var_get_ip
        inc res
        bne @s
        inc res+1
@s:     lda ops_lo
        jsr var_set_ip
        jmp chk_gt
op_dec_chk:                     ; dec, then branch if the value < ops[1]
        lda ops_lo
        jsr var_get_ip
        lda res
        bne @d
        dec res+1
@d:     dec res
        lda ops_lo
        jsr var_set_ip
        lda res                 ; value < ops[1] ?
        sta ops_lo
        lda res+1
        sta ops_hi
        jsr lt01
        jmp branch_c
chk_gt: lda res                 ; value > ops[1]  <=>  ops[1] < value
        sta ops_lo
        lda res+1
        sta ops_hi
        jsr swap01
        jsr lt01
        jmp branch_c

op_store:                       ; store (variable) value: in place
        lda ops_lo+1
        sta res
        lda ops_hi+1
        sta res+1
        lda ops_lo
        jsr var_set_ip
        jmp step
op_load:                        ; load (variable) -> result: in place
        lda ops_lo
        jsr var_get_ip
        jmp store_res
op_push:
        lda ops_lo
        sta res
        lda ops_hi
        sta res+1
        jsr push
        jmp step
op_pull:
        jsr pop
        lda ops_lo
        jsr var_set_ip
        jmp step
op_pop: jsr pop
        jmp step
op_jump:                        ; PC += offset - 2
        lda ops_lo
        sec
        sbc #2
        sta t0
        lda ops_hi
        sbc #0
        sta t1
        jsr pc_get
        jsr za_add_t
        jsr pc_set
        jmp step

; ---- Tables -----------------------------------------------------------------
; za = ops[0] + ops[1] (x 2 for words)
array_za:
        lda ops_lo+1
        sta t0
        lda ops_hi+1
        sta t1
        bcc @add                ; (C = 1: words)
        asl t0
        rol t1
@add:   clc
        lda ops_lo
        adc t0
        sta za
        lda ops_hi
        adc t1
        sta za+1
        lda #0
        sta za+2
        rts
op_loadw:
        sec
        jsr array_za
        jsr rd_word
        jmp store_res
op_loadb:
        clc
        jsr array_za
        jsr rd_byte
        ldx #0
        jmp store_ax
op_storew:
        sec
        jsr array_za
        lda ops_lo+2
        sta res
        lda ops_hi+2
        sta res+1
        jsr wr_word
        jmp step
op_storeb:
        clc
        jsr array_za
        lda ops_lo+2
        jsr wr_byte
        jmp step

; ---- Random numbers: a 16-bit xorshift (7, 9, 8) ------------------------------
; (the C++ reference uses the very same, so tests can compare games with chance)
; x ^= x << 7; x ^= x >> 9; x ^= x << 8, folded into 11 instructions
rng_next:
        lda rng+1
        lsr
        lda rng
        ror
        eor rng+1
        sta rng+1               ; the high byte of x ^= x << 7
        ror                     ; (x >> 9, with the low part of x << 7 in bit 7)
        eor rng
        sta rng
        eor rng+1
        sta rng+1               ; x ^= x << 8
        rts

seed_rng:
        lda ZSEED
        ora ZSEED+1
        beq @time
        lda ZSEED
        sta rng
        lda ZSEED+1
        sta rng+1
        rts
@time:  lda VID_FRAME           ; something that differs from run to run
        eor TIMER_LO
        sta rng
        lda VID_LINE
        ora #1
        sta rng+1
        rts

op_random:
        lda ops_hi
        bmi @seed
        ora ops_lo
        beq @reseed
        jsr rng_next            ; 1 .. n
        lda rng
        sta a16
        lda rng+1
        and #$7F
        sta a16+1
        lda ops_lo
        sta b16
        lda ops_hi
        sta b16+1
        jsr udiv16
        clc
        lda r16
        adc #1
        tay
        lda r16+1
        adc #0
        tax
        tya
        jmp store_ax
@seed:  sec                     ; negative: seed with -n (predictable)
        lda #0
        sbc ops_lo
        sta rng
        lda #0
        sbc ops_hi
        sta rng+1
        ora rng
        bne @z
        inc rng
        jmp @z
@reseed:
        jsr seed_rng
@z:     lda #0
        tax
        jmp store_ax

; ============================================================================
; Objects (version 3: 255 objects, 32 attributes, 9 bytes each)
; ============================================================================
; za = object A's entry: objects + 62 + 9 x (A - 1)
obj_za: sec
        sbc #1
        sta t0
        lda #0
        sta t1
        lda t0                  ; x 9 = x 8 + x 1
        asl
        rol t1
        asl
        rol t1
        asl
        rol t1
        clc
        adc t0
        sta za
        lda t1
        adc #0
        sta za+1
        clc
        lda za
        adc #62
        sta za
        bcc @c
        inc za+1
@c:     clc
        lda za
        adc h_objects
        sta za
        lda za+1
        adc h_objects+1
        sta za+1
        lda #0
        sta za+2
        rts

; object A's field X (4 parent, 5 sibling, 6 child) -> A
obj_get:
        stx t2
        jsr obj_za
        lda t2
        jsr za_plus_a
        jmp rd_byte
; object A's field X = Y
obj_put:
        stx t2
        sty t3
        jsr obj_za
        lda t2
        jsr za_plus_a
        lda t3
        jmp wr_byte
za_plus_a:
        clc
        adc za
        sta za
        bcc @r
        inc za+1
@r:     rts

op_get_parent:
        lda ops_lo
        ldx #4
        jsr obj_get
        ldx #0
        jmp store_ax
op_get_sibling:
        lda ops_lo
        ldx #5
        jmp get_link
op_get_child:
        lda ops_lo
        ldx #6
get_link:                       ; store the object, branch if it is not 0
        jsr obj_get
        sta t0
        ldx #0
        stx res+1
        sta res
        jsr fetch
        jsr var_set
        lda t0
        cmp #1                  ; C = 1 if not 0
        jmp branch_c
op_jin: lda ops_lo              ; is ops[0]'s parent ops[1]?
        ldx #4
        jsr obj_get
        cmp ops_lo+1
        beq @y
        clc
        jmp branch_c
@y:     sec
        jmp branch_c

; Attributes: byte A / 8, bit 7 - A mod 8
attr_za:
        lda ops_lo
        jsr obj_za
        lda ops_lo+1
        lsr
        lsr
        lsr
        jsr za_plus_a
        lda ops_lo+1
        and #7
        tax
        lda bitmask,x
        sta t1
        rts
bitmask: .byte $80, $40, $20, $10, $08, $04, $02, $01
op_test_attr:
        jsr attr_za
        jsr rd_byte
        and t1
        cmp #1
        jmp branch_c
op_set_attr:
        jsr attr_za
        jsr rd_byte
        ora t1
        jmp attr_back
op_clear_attr:
        jsr attr_za
        jsr rd_byte
        sta t2
        lda t1
        eor #$FF
        and t2
attr_back:
        pha                     ; (za moved on by one: back)
        lda za
        bne @d
        dec za+1
@d:     dec za
        pla
        jsr wr_byte
        jmp step

; Take object A out of its parent's list of children
unlink: sta t4
        ldx #4
        jsr obj_get             ; parent
        beq @r
        sta t5
        ldx #6
        jsr obj_get             ; the parent's first child
        cmp t4
        bne @find
        lda t4                  ; it's the first child: the parent's child = its sibling
        ldx #5
        jsr obj_get
        tay
        lda t5
        ldx #6
        jsr obj_put
        jmp @clear
@find:  sta t3                  ; walk the siblings to the one before it
@walk:  lda t3
        ldx #5
        jsr obj_get
        cmp t4
        beq @found
        sta t3
        jmp @walk
@found: lda t4
        ldx #5
        jsr obj_get
        tay                     ; previous.sibling = its sibling
        lda t3
        ldx #5
        jsr obj_put
@clear: lda t4
        ldx #4
        ldy #0
        jsr obj_put
        lda t4
        ldx #5
        ldy #0
        jsr obj_put
@r:     rts

op_remove_obj:
        lda ops_lo
        jsr unlink
        jmp step
op_insert_obj:                  ; ops[0] becomes ops[1]'s first child
        lda ops_lo
        jsr unlink
        lda ops_lo+1
        ldx #6
        jsr obj_get             ; the destination's first child ...
        tay
        lda ops_lo
        ldx #5
        jsr obj_put             ; ... is now our sibling
        lda ops_lo+1
        ldx #6
        ldy ops_lo
        jsr obj_put
        lda ops_lo
        ldx #4
        ldy ops_lo+1
        jsr obj_put
        jmp step

; Properties. za = object A's first property (after its short name)
props_za:
        jsr obj_za
        lda #7
        jsr za_plus_a
        jsr rd_word             ; the property table
        lda res
        sta za
        lda res+1
        sta za+1
        lda #0
        sta za+2
        jsr rd_byte             ; the name's length in words
        asl
        jmp za_plus_a

; Find property ops_lo+1 of object ops_lo: C = 1 found (za = its data, A = its length)
prop_find:
        lda ops_lo
        jsr props_za
@p:     jsr rd_byte             ; size byte: 32 x (length - 1) + number
        beq @no
        sta t0
        and #$1F
        cmp ops_lo+1
        beq @yes
        bcc @no                 ; (numbers go down: passed it)
        lda t0                  ; skip its data
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #1
        jsr za_plus_a
        jmp @p
@yes:   lda t0
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #1
        sec
        rts
@no:    clc
        rts

op_get_prop:
        jsr prop_find
        bcc @default
        cmp #1
        bne @word
        jsr rd_byte
        ldx #0
        jmp store_ax
@word:  jsr rd_word
        jmp store_res
@default:                       ; the default: objects + 2 x (number - 1)
        lda ops_lo+1
        sec
        sbc #1
        asl
        clc
        adc h_objects
        sta za
        lda h_objects+1
        adc #0
        sta za+1
        lda #0
        sta za+2
        jsr rd_word
        jmp store_res

op_get_prop_addr:
        jsr prop_find
        bcs @found
        lda #0
        tax
        jmp store_ax
@found: lda za
        ldx za+1
        jmp store_ax

op_get_prop_len:                ; from the data address: the size byte before it
        lda ops_lo
        ora ops_hi
        bne @nz
        lda #0
        tax
        jmp store_ax
@nz:    lda ops_lo
        sec
        sbc #1
        sta za
        lda ops_hi
        sbc #0
        sta za+1
        lda #0
        sta za+2
        jsr rd_byte
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #1
        ldx #0
        jmp store_ax

op_get_next_prop:               ; 0: the first property; else the one after it
        lda ops_lo
        jsr props_za
        lda ops_lo+1
        beq @first
@p:     jsr rd_byte
        beq @zero
        sta t0
        and #$1F
        sta t1
        lda t0
        lsr
        lsr
        lsr
        lsr
        lsr
        clc
        adc #1
        jsr za_plus_a
        lda t1
        cmp ops_lo+1
        bne @p
@first: jsr rd_byte
        and #$1F
        ldx #0
        jmp store_ax
@zero:  lda #0
        tax
        jmp store_ax

op_put_prop:
        jsr prop_find
        bcs @found
        lda #<t_noprop
        ldx #>t_noprop
        jmp fatal
@found: cmp #1
        bne @word
        lda ops_lo+2
        jsr wr_byte
        jmp step
@word:  lda ops_lo+2
        sta res
        lda ops_hi+2
        sta res+1
        jsr wr_word
        jmp step

; ============================================================================
; Text: Z-characters, 3 to a word, 5 bits each
; ============================================================================
; Print the z-string at za (zsrc = 1) or at the PC (zsrc = 0)
print_z:
        lda #0
        sta alpha
        sta abbr
        sta esc
        sta zend
@w:     lda zend
        bne @r
        jsr z_nextword
        lda zword               ; the high byte: end bit, char 1, 2 bits of char 2
        bpl @more
        lda #1
        sta zend
@more:  lda zword               ; char 1: bits 14-10
        lsr
        lsr
        and #$1F
        jsr z_char
        lda zword               ; char 2: bits 9-5 (2 bits here ...
        and #3
        asl
        asl
        asl
        sta t5
        lda zword+1             ; ... 3 bits in the low byte)
        lsr
        lsr
        lsr
        lsr
        lsr
        ora t5
        jsr z_char
        lda zword+1             ; char 3: bits 4-0
        and #$1F
        jsr z_char
        jmp @w
@r:     rts

z_nextword:
        lda zsrc
        bne @mem
        jsr fetch
        sta zword
        jsr fetch
        sta zword+1
        rts
@mem:   jsr rd_byte
        sta zword
        jsr rd_byte
        sta zword+1
        rts

; One z-char (A, 0..31)
z_char: ldx esc                 ; a ZSCII escape: two z-chars make 10 bits
        beq @noesc
        cpx #2
        bne @lo
        sta esc_hi
        dec esc
        rts
@lo:    sta t4
        lda #0
        sta esc
        lda esc_hi
        asl
        asl
        asl
        asl
        asl
        ora t4
        jmp out_char
@noesc: ldx abbr                ; an abbreviation's second z-char
        beq @noabbr
        jmp z_abbrev
@noabbr:
        cmp #0
        bne @n0
        lda #' '
        jmp out_char
@n0:    cmp #4
        bcs @n13
        sta abbr                ; 1..3: an abbreviation follows
        rts
@n13:   bne @n4
        lda #1                  ; 4: the next char from A1
        sta alpha
        rts
@n4:    cmp #5
        bne @letter
        lda #2                  ; 5: the next char from A2
        sta alpha
        rts
@letter:
        ldx alpha
        ldy #0
        sty alpha
        cpx #2
        bne @a01
        cmp #6
        bne @a2nl
        lda #2                  ; A2 6: a ZSCII escape
        sta esc
        rts
@a2nl:  cmp #7
        bne @a2
        lda #13                 ; A2 7: newline
        jmp out_char
@a2:    tax
        lda alpha2 - 6,x
        jmp out_char
@a01:   clc
        adc #'a' - 6
        cpx #1
        bne @lc
        sec
        sbc #'a' - 'A'
@lc:    jmp out_char
alpha2: .byte " ", 13, "0123456789.,!?_#'", '"', "/\-:()"

; Abbreviation 32 x (abbr - 1) + A: a word address in the table at h_abbr
z_abbrev:
        sta t4
        lda abbr
        sec
        sbc #1
        asl
        asl
        asl
        asl
        asl
        clc
        adc t4                  ; the index (0..95)
        ldx #0
        stx abbr
        asl                     ; x 2 bytes
        sta t4
        txa
        rol
        tax
        ; save where we are
        lda za
        sta sv_za
        lda za+1
        sta sv_za+1
        lda za+2
        sta sv_za+2
        lda zsrc
        sta sv_src
        lda zword
        sta sv_word
        lda zword+1
        sta sv_word+1
        lda zend
        sta sv_end
        clc
        lda t4
        adc h_abbr
        sta za
        txa
        adc h_abbr+1
        sta za+1
        lda #0
        sta za+2
        jsr rd_word             ; the abbreviation's word address
        lda res
        asl
        sta za
        lda res+1
        rol
        sta za+1
        lda #0
        rol
        sta za+2
        lda #1
        sta zsrc
        jsr print_z             ; (abbreviations don't contain abbreviations)
        lda sv_za
        sta za
        lda sv_za+1
        sta za+1
        lda sv_za+2
        sta za+2
        lda sv_src
        sta zsrc
        lda sv_word
        sta zword
        lda sv_word+1
        sta zword+1
        lda sv_end
        sta zend
        lda #0
        sta alpha
        rts

op_print:                       ; the string after the instruction
        lda #0
        sta zsrc
        jsr print_z
        jmp step
op_print_ret:
        lda #0
        sta zsrc
        jsr print_z
        lda #13
        jsr out_char
        jmp op_rtrue
op_print_addr:
        lda ops_lo
        ldx ops_hi
        jsr za_set
        jmp print_mem
op_print_paddr:
        lda ops_lo
        asl
        sta za
        lda ops_hi
        rol
        sta za+1
        lda #0
        rol
        sta za+2
print_mem:
        lda #1
        sta zsrc
        jsr print_z
        jmp step
op_print_obj:
        lda ops_lo
        jsr obj_name
        jmp step
; Print object A's short name
obj_name:
        jsr obj_za
        lda #7
        jsr za_plus_a
        jsr rd_word
        lda res
        sta za
        lda res+1
        sta za+1
        lda #0
        sta za+2
        jsr rd_byte             ; (its length in words; the string follows)
        beq @r
        lda #1
        sta zsrc
        jmp print_z
@r:     rts
op_print_char:
        lda ops_lo
        jsr out_char
        jmp step
op_new_line:
        lda #13
        jsr out_char
        jmp step
op_print_num:
        lda ops_lo
        ldx ops_hi
        jsr print_num
        jmp step
; Print A (low) X (high) as a signed number
print_num:
        sta a16
        stx a16+1
        txa
        bpl @pos
        jsr neg_a16
        lda #'-'
        jsr out_char
@pos:   lda #0
        sta t2                  ; digits on the stack
@d:     lda #10
        sta b16
        lda #0
        sta b16+1
        jsr udiv16
        lda r16
        pha
        inc t2
        lda q16
        sta a16
        lda q16+1
        sta a16+1
        ora a16
        bne @d
@o:     pla
        ora #'0'
        jsr out_char
        dec t2
        bne @o
        rts

; ---- Output stream 3: text into a table (VAR 19) ----------------------------
op_output_stream:
        lda ops_lo
        cmp #3
        beq @on
        cmp #<-3
        bne @done
        lda ops_hi
        cmp #$FF
        bne @done
        ; -3: off: the count goes into the table's first word
        lda stream3
        beq @done
        lda #0
        sta stream3
        lda s3_table
        ldx s3_table+1
        jsr za_set
        lda s3_count
        sta res
        lda s3_count+1
        sta res+1
        jsr wr_word
@done:  jmp step
@on:    lda #1
        sta stream3
        lda ops_lo+1
        sta s3_table
        lda ops_hi+1
        sta s3_table+1
        clc
        lda s3_table
        adc #2
        sta s3_addr
        lda s3_table+1
        adc #0
        sta s3_addr+1
        lda #0
        sta s3_addr+2
        sta s3_count
        sta s3_count+1
        jmp step

; ============================================================================
; Output: one character (ZSCII in A) -> word wrap -> the kernel (screen + serial)
; ============================================================================
out_char:
        ldx to_status           ; into the status line?
        bne @status
        ldx stream3             ; into a table (output stream 3)?
        beq @screen
        pha                     ; the character, then za: kept on the stack
        lda za
        pha
        lda za+1
        pha
        lda za+2
        pha
        lda s3_addr
        sta za
        lda s3_addr+1
        sta za+1
        lda #0
        sta za+2
        tsx
        lda $0104,x             ; the character
        jsr wr_byte
        lda za
        sta s3_addr
        lda za+1
        sta s3_addr+1
        pla
        sta za+2
        pla
        sta za+1
        pla
        sta za
        pla
        inc s3_count
        bne @r3
        inc s3_count+1
@r3:    rts
@status:
        ldx st_col
        cpx #80
        bcs @r3
        sta STATUSBUF,x
        inc st_col
        rts
@screen:
        cmp #13
        beq newline
        cmp #' '
        beq @space
        ldx wlen                ; a letter: into the word
        sta WORDBUF,x
        inx
        stx wlen
        cpx #WIDTH
        bcc @r
        jsr flush_word          ; (a word as wide as the screen)
@r:     rts
@space: jsr flush_word
        lda col
        cmp #WIDTH
        bcs newline             ; (a space at the end of a line: the line ends)
        lda #' '
        jsr K_CHROUT
        inc col
        rts

; Print the word collected so far, on a new line if it doesn't fit
flush_word:
        lda wlen
        beq @r
        clc
        adc col
        cmp #WIDTH + 1
        bcc @fits
        jsr line_end
@fits:  ldx #0
@c:     lda WORDBUF,x
        jsr K_CHROUT
        inx
        cpx wlen
        bne @c
        lda col
        clc
        adc wlen
        sta col
        lda #0
        sta wlen
@r:     rts

newline:
        jsr flush_word
line_end:                       ; (the line ends here: the word so far goes on the next)
        jsr K_CRLF
        lda #0
        sta col
        jsr draw_status         ; (the screen may have scrolled under it)
        inc lines
        lda lines
        cmp #TEXTROWS
        bcc @r
        lda ZTEST               ; tests: no [MORE]
        and #1
        bne @reset
        lda #<t_more
        ldx #>t_more
        jsr K_PUTS
@key:   jsr K_CHKIN
        bcc @key
        lda #CR                 ; erase it
        jsr K_CHROUT
        ldx #6
@sp:    lda #' '
        jsr K_CHROUT
        dex
        bne @sp
        lda #CR
        jsr K_CHROUT
@reset: lda #0
        sta lines
@r:     rts

; ============================================================================
; The status line: the room on the left, the score and moves on the right
; ============================================================================
op_show_status:
        jsr make_status
        jsr draw_status
        jmp step

make_status:
        ldx #79                 ; blank
        lda #' '
@b:     sta STATUSBUF,x
        dex
        bpl @b
        lda #1
        sta st_col
        lda #$FF
        sta to_status
        lda #16                 ; global 0: the room (an object)
        jsr var_get
        lda res
        beq @noroom
        jsr obj_name
@noroom:
        lda h_flags1            ; bit 1: a "time" game (score/moves otherwise)
        and #$02
        bne @time
        lda #52
        sta st_col
        lda #<t_score
        ldx #>t_score
        jsr st_puts
        lda #17                 ; global 1: the score
        jsr var_get
        lda res
        ldx res+1
        jsr print_num
        lda #66
        sta st_col
        lda #<t_moves
        ldx #>t_moves
        jsr st_puts
        lda #18                 ; global 2: the moves
        jsr var_get
        lda res
        ldx res+1
        jsr print_num
        jmp @done
@time:  lda #60
        sta st_col
        lda #<t_time
        ldx #>t_time
        jsr st_puts
        lda #17                 ; global 1: hours, global 2: minutes
        jsr var_get
        lda res
        ldx res+1
        jsr print_num
        lda #':'
        jsr out_char
        lda #18
        jsr var_get
        lda res
        cmp #10
        bcs @two
        lda #'0'
        jsr out_char
@two:   lda res
        ldx res+1
        jsr print_num
@done:  lda #0
        sta to_status
        rts

; a 0-terminated string (A/X) into the status line
st_puts:
        sta ptr1
        stx ptr1+1
        ldy #0
@c:     lda (ptr1),y
        beq @r
        jsr out_char            ; (Y kept on the status path)
        iny
        bne @c
@r:     rts

; The status line onto the screen's top row (map row SCROLL), reversed colors
draw_status:
        lda VID_SCROLL
        and #31
        tax                     ; the text map's row: video address row x 256
        lda #0
        sta VID_ADDR_L
        stx VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        ldx #0
@c:     lda STATUSBUF,x
        sta VID_DATA
        lda #STATUS_COLOR
        sta VID_DATA
        inx
        cpx #80
        bne @c
        rts

; ============================================================================
; Input: sread (text buffer, parse buffer)
; ============================================================================
op_sread:
        jsr make_status
        jsr draw_status
        jsr flush_word
        lda #0
        sta lines
        lda ops_lo
        sta text_addr
        lda ops_hi
        sta text_addr+1
        lda ops_lo+1
        sta parse_addr
        lda ops_hi+1
        sta parse_addr+1
        lda text_addr           ; byte 0: the most characters
        ldx text_addr+1
        jsr za_set
        jsr rd_byte
        sec
        sbc #1
        cmp #WIDTH - 1
        bcc @mx
        lda #WIDTH - 2
@mx:    tay
        lda #<LINEBUF
        ldx #>LINEBUF
        jsr K_RDLINE            ; edit a line on the screen (or typed over serial)
        stx llen
        jsr K_CRLF
        lda #0
        sta col
        ; the line, in lower case, into the text buffer from byte 1; a 0 after it
        lda text_addr
        ldx text_addr+1
        jsr za_set
        jsr za_inc
        ldx #0
@cp:    cpx llen
        beq @end
        lda LINEBUF,x
        cmp #'A'
        bcc @put
        cmp #'Z' + 1
        bcs @put
        ora #$20
        sta LINEBUF,x
@put:   stx t2
        jsr wr_byte
        ldx t2
        inx
        bne @cp
@end:   lda #0
        jsr wr_byte
        jsr tokenise
        jsr draw_status         ; (the line may have scrolled the screen)
        jmp step

; Split LINEBUF into words; look each up in the dictionary; fill the parse buffer:
; byte 1 = the number of words, then for each: dictionary address (word), length,
; position (in the text buffer: 1 = its first character).
tokenise:
        lda parse_addr
        ldx parse_addr+1
        jsr za_set
        jsr rd_byte
        sta maxwords
        lda #0
        sta wcount
        ldx #0                  ; X: where we are in the line
@skip:  cpx llen
        bcs @done
        lda LINEBUF,x
        cmp #' '
        bne @word
        inx
        bne @skip
@word:  stx wstart
        jsr is_separator        ; a separator is a word of its own
        bcc @letters
        inx
        jmp @got
@letters:
        inx
        cpx llen
        bcs @got
        lda LINEBUF,x
        cmp #' '
        beq @got
        jsr is_separator
        bcc @letters
@got:   stx t2                  ; the word: wstart .. X-1
        lda wcount
        cmp maxwords
        bcs @done
        jsr lookup              ; -> res = dictionary address or 0
        jsr parse_entry
        inc wcount
        ldx t2
        jmp @skip
@done:  lda parse_addr          ; byte 1: how many words
        ldx parse_addr+1
        jsr za_set
        jsr za_inc
        lda wcount
        jmp wr_byte

; C = 1 if A is one of the dictionary's word separators (X kept)
is_separator:
        sta t3
        stx t4
        lda h_dict
        ldx h_dict+1
        jsr za_set
        jsr rd_byte
        sta t5                  ; how many
@s:     lda t5
        beq @no
        jsr rd_byte
        cmp t3
        beq @yes
        dec t5
        jmp @s
@yes:   ldx t4
        lda t3
        sec
        rts
@no:    ldx t4
        lda t3
        clc
        rts

; Write the parse entry wcount: res (address), length, position
parse_entry:
        lda wcount              ; parse + 2 + 4 x n
        asl
        asl
        clc
        adc #2
        clc
        adc parse_addr
        sta za
        lda parse_addr+1
        adc #0
        sta za+1
        lda #0
        sta za+2
        jsr wr_word
        lda t2
        sec
        sbc wstart
        jsr wr_byte             ; length
        lda wstart
        clc
        adc #1
        jmp wr_byte             ; position (byte 0 is the length)

; Encode LINEBUF[wstart .. t2) as 6 z-chars (4 bytes, version 3) and find it
lookup: ldx #0                  ; 6 z-chars, padded with 5
        lda #5
@pad:   sta enc,x
        inx
        cpx #6
        bne @pad
        ldx wstart
        ldy #0                  ; Y: z-chars made
@ch:    cpx t2
        beq @pack
        cpy #6
        bcs @pack
        lda LINEBUF,x
        cmp #'a'
        bcc @other
        cmp #'z' + 1
        bcs @other
        sec                     ; a..z: 6..31
        sbc #'a' - 6
        sta enc,y
        iny
        inx
        bne @ch
@other: stx t4                  ; in A2? shift (5), then its code
        ldx #0
@a2:    cmp alpha2+2,x
        beq @in2
        inx
        cpx #24
        bne @a2
        ldx t4                  ; not there: a ZSCII escape: 5, 6, high, low
        sta t5
        lda #5
        sta enc,y
        iny
        cpy #6
        bcs @pack
        lda #6
        sta enc,y
        iny
        cpy #6
        bcs @pack
        lda t5
        lsr
        lsr
        lsr
        lsr
        lsr
        sta enc,y
        iny
        cpy #6
        bcs @pack
        lda t5
        and #$1F
        sta enc,y
        iny
        inx
        jmp @ch
@in2:   txa
        clc
        adc #8                  ; A2: z-char 8 = '0' (6 escape, 7 newline)
        pha
        lda #5
        sta enc,y
        iny
        pla
        cpy #6
        bcs @pack2
        sta enc,y
        iny
@pack2: ldx t4
        inx
        jmp @ch
@pack:  ; 6 z-chars -> 2 words: [c0 c1 c2] [c3 c4 c5], the end bit in the second
        lda enc
        asl
        asl
        sta t0
        lda enc+1
        lsr
        lsr
        lsr
        ora t0
        sta t0                  ; byte 0
        lda enc+1
        asl
        asl
        asl
        asl
        asl
        ora enc+2
        sta t1                  ; byte 1
        lda enc+3
        asl
        asl
        sta t3
        lda enc+4
        lsr
        lsr
        lsr
        ora t3
        ora #$80                ; (the end)
        sta t3                  ; byte 2
        lda enc+4
        asl
        asl
        asl
        asl
        asl
        ora enc+5
        sta t4                  ; byte 3
        ; the dictionary: separators, entry length, entry count, entries (sorted)
        lda h_dict
        ldx h_dict+1
        jsr za_set
        jsr rd_byte
        jsr za_plus_a           ; skip the separators
        jsr rd_byte
        sta dict_len
        jsr rd_word
        lda res
        sta dict_n
        lda res+1
        sta dict_n+1
@e:     lda dict_n
        ora dict_n+1
        beq @none
        lda za                  ; this entry's address
        sta ptr1
        lda za+1
        sta ptr1+1
        jsr rd_byte
        cmp t0
        bne @next
        jsr rd_byte
        cmp t1
        bne @next
        jsr rd_byte
        cmp t3
        bne @next
        jsr rd_byte
        cmp t4
        bne @next
        lda ptr1
        sta res
        lda ptr1+1
        sta res+1
        rts
@next:  lda ptr1                ; the next entry
        clc
        adc dict_len
        sta za
        lda ptr1+1
        adc #0
        sta za+1
        lda #0
        sta za+2
        lda dict_n
        bne @dn
        dec dict_n+1
@dn:    dec dict_n
        jmp @e
@none:  lda #0
        sta res
        sta res+1
        rts

; ============================================================================
; Save, restore, restart, verify, quit
; ============================================================================
; A file name (NAMEBUF, 0-terminated): "File? " + a line; empty = ZORKn.SAV
ask_name:
        jsr flush_word
        lda #<t_file
        ldx #>t_file
        jsr K_PUTS
        lda #<NAMEBUF
        ldx #>NAMEBUF
        ldy #24
        jsr K_RDLINE
        stx t0
        jsr K_CRLF
        lda #0
        sta col
        ldx t0
        bne @have
@def:   lda t_default,x
        sta NAMEBUF,x
        beq @n
        inx
        bne @def
@n:     lda story_no
        sta NAMEBUF+4
        rts
@have:  lda #0
        sta NAMEBUF,x
        rts

; The game's state: "MZ3", PC (3), the stack's size (2), fp (2), nlocals,
; the stack, the dynamic memory.
op_save:
        jsr ask_name
        lda #<NAMEBUF
        ldx #>NAMEBUF
        ldy #1
        jsr K_OPEN
        bcc @ok
        jmp @fail
@ok:    lda #'M'
        jsr K_WRITE
        lda #'Z'
        jsr K_WRITE
        lda #'3'
        jsr K_WRITE
        jsr pc_get              ; the PC: at the branch byte of this save
        lda za
        jsr K_WRITE
        lda za+1
        jsr K_WRITE
        lda za+2
        jsr K_WRITE
        lda zsp
        jsr K_WRITE
        lda zsp+1
        jsr K_WRITE
        lda fp
        jsr K_WRITE
        lda fp+1
        jsr K_WRITE
        lda nlocals
        jsr K_WRITE
        lda #<ZSTACK            ; the stack
        sta ptr1
        lda #>ZSTACK
        sta ptr1+1
        ldy #0
@s:     lda ptr1
        cmp zsp
        bne @sb
        lda ptr1+1
        cmp zsp+1
        beq @dyn
@sb:    lda (ptr1),y
        jsr K_WRITE
        inc ptr1
        bne @s
        inc ptr1+1
        bne @s
@dyn:   lda #0                  ; the dynamic memory: Z-addresses 0 .. static base
        sta za
        sta za+1
        sta za+2
@d:     lda za
        cmp h_static
        bne @db
        lda za+1
        cmp h_static+1
        beq @close
@db:    jsr rd_byte
        jsr K_WRITE
        jmp @d
@close: jsr K_CLOSE
        sec
        jmp branch_c
@fail:  jsr K_CLOSE
        clc
        jmp branch_c

op_restore:
        jsr ask_name
        lda #<NAMEBUF
        ldx #>NAMEBUF
        ldy #0
        jsr K_OPEN
        bcc @ok
        jmp @fail
@ok:    jsr K_READ
        cmp #'M'
        bne @bad0
        jsr K_READ
        cmp #'Z'
        bne @bad0
        jsr K_READ
        cmp #'3'
        beq @hdr
@bad0:  jmp @bad
@hdr:
        ldx #0
@h:     jsr K_READ              ; PC, zsp, fp, nlocals -> enc (8 bytes)
        sta enc,x
        inx
        cpx #8
        bne @h
        lda #<ZSTACK
        sta ptr1
        lda #>ZSTACK
        sta ptr1+1
        ldy #0
@s:     lda ptr1
        cmp enc+3
        bne @sb
        lda ptr1+1
        cmp enc+4
        beq @dyn
@sb:    jsr K_READ
        sta (ptr1),y
        inc ptr1
        bne @s
        inc ptr1+1
        bne @s
@dyn:   lda #0
        sta za
        sta za+1
        sta za+2
@d:     lda za
        cmp h_static
        bne @db
        lda za+1
        cmp h_static+1
        beq @done
@db:    jsr K_READ
        jsr wr_byte
        jmp @d
@done:  jsr K_CLOSE
        lda enc+3
        sta zsp
        lda enc+4
        sta zsp+1
        lda enc+5
        sta fp
        lda enc+6
        sta fp+1
        lda enc+7
        sta nlocals
        lda enc
        sta za
        lda enc+1
        sta za+1
        lda enc+2
        sta za+2
        jsr pc_set              ; at the save's branch byte: continue as if it succeeded
        sec
        jmp branch_c
@bad:   jsr K_CLOSE             ; (not one of our files: carry on as before)
@fail:  clc
        jmp branch_c

op_restart:
        jsr flush_word
        jmp restart

; verify: the sum of the bytes from $40 to the end = the header's checksum
op_verify:
        lda #$1A                ; the file's length / 2
        jsr hdr_word
        stx ptr1
        sta ptr1+1
        asl ptr1                ; x 2: the end (17 bits: ptr2 = bit 16)
        rol ptr1+1
        lda #0
        rol
        sta ptr2
        lda #$1C
        jsr hdr_word
        stx ptr2+1              ; (the checksum: high in A)
        sta t5
        lda #$40
        sta za
        lda #0
        sta za+1
        sta za+2
        sta a16
        sta a16+1
@b:     lda za
        cmp ptr1
        bne @add
        lda za+1
        cmp ptr1+1
        bne @add
        lda za+2
        cmp ptr2
        beq @cmp
@add:   jsr rd_orig
        clc
        adc a16
        sta a16
        bcc @b
        inc a16+1
        jmp @b
@cmp:   lda a16
        cmp ptr2+1
        bne @no
        lda a16+1
        cmp t5
        bne @no
        sec
        jmp branch_c
@no:    clc
        jmp branch_c

; rd_byte, but the dynamic memory as it was loaded (banks 1, 2 -> 17, 18)
rd_orig:
        jsr za_map
        lda mbank
        cmp #3
        bcs @n
        adc #PRISTINE - 1
        sta RAMBANK
@n:     ldy #0
        lda (mptr),y
        pha
        jsr za_inc
        pla
        rts

op_quit:
        jsr flush_word
        jsr K_CRLF
leave_quiet:
        lda BANK                ; the BASIC ROM back
        and #<~BANK_BASIC_OFF
        sta BANK
        lda #0
        sta RAMBANK
        sta RL_MODE
        lda old_speed
        sta SPEED
        jmp BASIC_COLD          ; (the game used BASIC's memory: start fresh)

; A fatal error: the message (A/X), the PC, then back to BASIC
fatal:  pha
        txa
        pha
        jsr flush_word
        jsr K_CRLF
        pla
        tax
        pla
        jsr K_PUTS
        lda #<t_at
        ldx #>t_at
        jsr K_PUTS
        jsr pc_get
        lda za+2
        jsr K_PRBYTE
        lda za+1
        jsr K_PRBYTE
        lda za
        jsr K_PRBYTE
        lda #' '
        jsr K_CHROUT
        lda opcode
        jsr K_PRBYTE
        jsr K_CRLF
        jmp leave_quiet

; ============================================================================
; Text
; ============================================================================
t_banner: .byte FF, "THE MIRAGE 64 Z-MACHINE", CR, LF, CR, LF
          .byte "  1  ZORK I: THE GREAT UNDERGROUND EMPIRE", CR, LF
          .byte "  2  ZORK II: THE WIZARD OF FROBOZZ", CR, LF
          .byte "  3  ZORK III: THE DUNGEON MASTER", CR, LF, CR, LF
          .byte "WHICH ONE (1-3, Q: QUIT)? ", 0
t_path:   .byte "/ZORK/ZORK"
t_path_n: .byte "1.Z3", 0
t_noload: .byte "?CAN'T LOAD THE STORY (/ZORK/ZORKn.Z3)", CR, LF, 0
t_more:   .byte "[MORE]", 0
t_score:  .byte "Score: ", 0
t_moves:  .byte "Moves: ", 0
t_time:   .byte "Time: ", 0
t_file:   .byte "File name (empty: ZORKn.SAV)? ", 0
t_default: .byte "ZORK1.SAV", 0
t_overflow: .byte "?Z-MACHINE STACK OVERFLOW", 0
t_div0:   .byte "?Z-MACHINE: DIVISION BY ZERO", 0
t_badop:  .byte "?Z-MACHINE: UNKNOWN INSTRUCTION", 0
t_noprop: .byte "?Z-MACHINE: NO SUCH PROPERTY", 0
t_at:     .byte " AT ", 0

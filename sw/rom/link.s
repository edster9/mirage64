; ============================================================================
; Mirage 64 — Mirage Link: the PC drives the Mirage 64 over serial (sw/rom/link.s)
; ============================================================================
; `m64 put pacman.prg GAMES/` on the PC copies a file onto the SD card of a
; RUNNING Mirage 64, over the serial cable it already has. The work is split:
;
;   the Mirage 64 (this file, ~200 bytes of ROM) knows only three things:
;       READ memory, WRITE memory, CALL a routine
;   the PC (m64, sim/common/link_client.cpp) does everything else with them:
;       it calls the kernel's own jump table (K_OPEN, K_DIRNEXT, K_CLOSE ...),
;       and for the fast parts (streaming a file) it first WRITEs a small
;       helper program into RAM and CALLs that (sw/link/stubs.s).
;
; Debuggers have worked like this for decades (GDB's "remote stub" on a
; small board: read memory, write memory, continue), and so do flashing tools
; like esptool, which upload a "stub" to the chip's RAM first. The ROM part
; stays tiny and never needs to change for new PC tools.
;
; A packet from the PC (the SOH has already been taken by ser_chkin):
;
;   SOH  cmd  addr-lo  addr-hi  len  data[len]  sum
;        sum = cmd + addr-lo + addr-hi + len + data, mod 256 (a checksum)
;
;   'R'  read memory     data = [n]          -> answer: the n bytes at addr
;   'W'  write memory    data = the bytes    (stored as they arrive) -> nothing
;   'C'  call addr       data = [A, X, Y]    -> answer: [A, X, Y, P] after its RTS
;
; The answer:   SOH  status  len  data[len]  sum      (sum = status + len + data)
;   status 0 = done, 1 = the packet's checksum was wrong, 2 = unknown command
;
; Byte stuffing: the PC never sends a $03. The UART treats every $03 it
; receives as Ctrl-C (its INTR flag, which stops a BASIC program), so a file
; containing $03 bytes would "press Ctrl-C". After the SOH, the PC sends $03
; and $10 as two bytes: DLE ($10, "data link escape"), then the byte XOR $20.
; (PPP and HDLC escape their special bytes the same way.) The checksum is
; over the bytes before escaping.
;
; A 'C' is only made after the checksum is checked. A 'W' with a bad checksum
; has already stored its bytes: the PC just sends it again.
;
; When is a packet served? Whenever something asks the serial port for input
; (ser_chkin): BASIC's READY prompt, INPUT, GET, the monitor. A program that
; never asks can't be reached: then the PC resets the Mirage 64 with a BREAK
; (see rtl/glue/reset_ctl.v) and talks to it right after.
;
; If a packet stops halfway (a byte lost), the 6502 gives up after ~0.3 s
; and the PC tries again.
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.export link_packet, link_typed
.import ser_out
.importzp str_ptr

; While a packet is handled, `puts` isn't running: its pointer is ours.
lk_ptr = str_ptr                ; the packet's address

.segment "KBSS"
lk_cmd:  .res 1
lk_len:  .res 1
lk_par:  .res 4                 ; 'R' / 'C' data; then the call's A, X, Y, P
lk_sum:  .res 1                 ; checksum, in and out
lk_chk:  .res 1
lk_xs:   .res 1                 ; our caller's X, Y (ser_chkin keeps them)
lk_ys:   .res 1
lk_sp:   .res 1                 ; the stack, to give up from anywhere
lk_t:    .res 2                 ; timeout counter

.segment "KERNEL"

; ----------------------------------------------------------------------------
; link_packet: an SOH has arrived: take the rest of the packet, do it, answer.
; (A lost; X, Y kept)
; ----------------------------------------------------------------------------
link_packet:
        stx lk_xs
        sty lk_ys
        tsx
        stx lk_sp
        lda #0
        sta lk_sum
        jsr lk_get              ; the header
        sta lk_cmd
        jsr lk_get
        sta lk_ptr
        jsr lk_get
        sta lk_ptr+1
        jsr lk_get
        sta lk_len
        ldy #0                  ; the data: into memory ('W'), or into lk_par
@data:  cpy lk_len
        beq @check
        jsr lk_get
        ldx lk_cmd
        cpx #'W'
        bne @par
        sta (lk_ptr),y
        jmp @next
@par:   cpy #4
        bcs @next               ; (more than 4: ignored)
        sta lk_par,y
@next:  iny
        bne @data
@check: lda lk_sum              ; the checksum
        sta lk_chk
        jsr lk_get
        cmp lk_chk
        bne @bad
        lda lk_cmd
        cmp #'R'
        beq lk_read
        cmp #'C'
        beq lk_call
        eor #'W'                ; 'W': A = 0 = done, nothing more to say
        beq @reply
        lda #2                  ; an unknown command
        .byte $2C               ; (BIT abs: skips the next instruction)
@bad:   lda #1                  ; a wrong checksum
@reply: ldx #0
        jsr lk_begin
        jmp lk_end

; ---- 'R': read memory ---------------------------------------------------------
lk_read:
        ldx lk_par              ; n bytes
        lda #0
        jsr lk_begin
        ldy #0
@loop:  cpy lk_par
        beq lk_end
        lda (lk_ptr),y
        jsr lk_put
        iny
        bne @loop

; ---- 'C': call a routine with A, X, Y; answer A, X, Y, P ------------------------
; (The routine must not wait for serial input itself: that would start a
; second packet inside this one.)
lk_call:
        lda lk_par
        ldx lk_par+1
        ldy lk_par+2
        jsr lk_go
        php
        sta lk_par
        stx lk_par+1
        sty lk_par+2
        pla
        sta lk_par+3
        ldx #4
        lda #0
        jsr lk_begin
        ldy #0
@loop:  lda lk_par,y
        jsr lk_put
        iny
        cpy #4
        bne @loop
        ; (falls through)

; ---- The end: the answer's checksum, and back to whoever asked for input ------
lk_end: lda lk_sum
        jsr ser_out
lk_quit:
        ldx lk_sp               ; (also the way out after a timeout)
        txs
        ldx lk_xs
        ldy lk_ys
        rts

lk_go:  jmp (lk_ptr)

; lk_begin: start the answer: SOH, status A, length X.
lk_begin:
        pha
        lda #SOH
        jsr ser_out
        lda #0
        sta lk_sum
        pla
        jsr lk_put
        txa
        ; (falls through)
; lk_put: send A, count it in the checksum.                       (X, Y kept)
lk_put: jsr ser_out
        clc
        adc lk_sum
        sta lk_sum
        rts

; lk_get: the next byte of the packet -> A (un-escaped), counted in the checksum.
; Nothing for ~0.3 s (at 3.15 MHz): give up on this packet.        (X, Y kept)
lk_get: jsr lk_raw
        cmp #DLE
        bne @plain
        jsr lk_raw              ; DLE, x: the byte is x XOR $20
        eor #$20
@plain: pha
        clc
        adc lk_sum
        sta lk_sum
        pla
        rts

lk_raw: lda #0
        sta lk_t
        sta lk_t+1
@wait:  bit UART_STATUS
        bmi @got
        inc lk_t
        bne @wait
        inc lk_t+1
        bne @wait
        jmp lk_quit
@got:   lda UART_DATA
        rts

; ----------------------------------------------------------------------------
; link_typed: the next character the PC "typed" (K_CHKIN calls this while
; LINK_TYPE bit 7 is set): LINK_BUF holds a line ending in CR, LINK_TYPE's
; low bits say how far we are. The CR ends the typing. `m64 run` types
; RUN"NAME" this way; a program can too: the C64's keyboard-buffer trick.
; -> C = 1, A = the character                                       (X, Y kept)
; ----------------------------------------------------------------------------
link_typed:
        stx lk_t
        lda LINK_TYPE
        inc LINK_TYPE
        and #$7F
        tax
        lda LINK_BUF,x
        cmp #CR
        bne @more
        ldx #0
        stx LINK_TYPE           ; the line is complete
@more:  ldx lk_t
        sec
        rts

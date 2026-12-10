; ============================================================================
; Mirage 64 — SIDPLAY's player: Commodore 64 music on the Mirage 64 (sw/apps/sidcore.s, at $0320)
; ============================================================================
;   RUN "SIDPLAY": the menu (sw/apps/sidplay.s, at $C000) lists /MUSIC, copies
;   this player to $0320, puts the chosen file's path in LINK_BUF and jumps here.
;   keys while playing: N next song, P previous song, Q (or Esc, Ctrl+C): back to
;   the menu (loaded again from the card: the tune may have used its memory)
;
; A .sid file (the High Voltage SID Collection's format) holds a C64 tune's own
; 6502 code and a header that says where it goes, which routine starts it
; (INIT) and which one plays it (PLAY, 50 times a second). This program:
;
;   1. reads the header, loads the code where it belongs (the DOS: K_OPEN, K_READ)
;   2. programs the timer at $DC00 (the C64 CIA's): 50 beats a second, or what
;      the tune asks for, and the sound chip's model and clock (PAL/NTSC)
;   3. calls INIT, then PLAY on every beat
;
; Two things make a C64 tune at home here:
;   - Zero page: tunes use it freely, and so does our kernel ($E0-$FF). So
;     around every call the kernel's part is SWAPPED with the tune's own copy
;     (ZP_SAVE). (The rest, BASIC's, is the tune's: BASIC isn't running.)
;   - ROMs: a tune may live at $A000-$BFFF or $E000-$FFFF, where the C64 has RAM
;     and we have ROMs. During its calls those ROMs are switched off (BANK).
;
; Tunes without a PLAY routine (Phase 10) install their own interrupt handler
; at $0314 (CINV), as on a C64. SIDPLAY plays the part of the interrupt: on
; every beat it does what the 6502 and the C64's kernel do (push a return
; address, the flags, A, X, Y; jump through $0314), and puts the C64 kernel's
; ending at $EA31/$EA7E/$EA81 in the RAM under our kernel ROM.
;
; RSID tunes (Day 8) expect a C64 as its kernel leaves it: $01 = $37, the CIA
; timer interrupting ~60 times a second. INIT then sets up what it wants: the
; VIC-II's raster interrupt ($D01A bit 0: once a frame, 50 Hz), or the timer;
; its handler at $0314, or (ROMs off, $01 = $35) straight in the 6502's vector
; at $FFFE. After INIT, SIDPLAY looks at which, and calls that on every beat.
;
; The DOS's memory ($9B00-$9FFF): a tune's bytes for it are PARKED in banked RAM
; while loading, and swapped in around every call to the tune: between calls
; the kernel and the DOS find their memory as they left it. (2.5 KB copied per
; beat: the CPU runs at 25 MHz while a tune is parked.)
;
; The menu checks that a tune fits (not below $0800, not into I/O) and shows its
; title, composer and where it loads; this player reads the header again.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

ZPBUF     = ZP_SAVE             ; the tune's $E0-$FF while the kernel's are in place
HDR       = LINK_BUF            ; the header, read here ($0200: free once the file is open)

; Variables: in the free RAM at $0300 (our program fills $0320-$07FF)
load_at   = $0300               ; (2) where the tune's code starts
init_addr = $0302               ; (2) INIT
play_addr = $0304               ; (2) PLAY (0: through the tune's interrupt vector)
banks     = $0306               ; ROMs to switch off during calls (BANK), and the NTSC bit
model     = $0307
song      = $0308
last_frame = $0309
frames    = $030A
seconds   = $030B
minutes   = $030C
old_cinv  = $030D               ; (2) the interrupt vector before the tune changed it
old_ien   = $030F               ; the video chip's interrupt enables before
divisor   = $0310               ; (decimal)
parked    = $0313               ; PARK: the tune has bytes for $9B00-$9FFF, in banked RAM; else 0
PARK      = 1                   ; that bank (Zork's: free while SIDPLAY runs)
MENU_SEL  = $0311               ; the menu's: the tune chosen (kept while a tune plays)
MENU_FLAG = $0312               ; MENU_BACK: the menu was started again by the player
MENU_BACK = $A5
MENU_START = $C000              ; (the menu, sw/apps/sidplay.s)

ptr       = $02                 ; our zero page (BASIC's: free, BASIC isn't running)

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  sei                     ; no interrupts while we play: the beat is polled
        lda CINV
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda VID_IEN
        sta old_ien
        lda SPEED
        sta old_speed
        lda #0
        sta parked
        lda #<LINK_BUF          ; the file the menu chose (its path in LINK_BUF)
        ldx #>LINK_BUF
        ldy #0
        jsr K_OPEN
        bcc load
        jmp dos_error

; ---- Read the header ---------------------------------------------------------
load:   ldy #0
@hdr:   jsr getc                ; the fixed part first (to $76: v1 headers end there)
        sta HDR,y
        iny
        cpy #$76
        bne @hdr
        lda HDR+6               ; data offset > $76: a v2 header (flags at $76)
        bne @bad
        lda HDR+7
        cmp #$76
        beq @v1
@more:  jsr getc
        sta HDR,y
        iny
        cpy HDR+7
        bne @more
        jmp @checked
@v1:    lda #0
        sta HDR+$77             ; (no flags: PAL, 6581)
@checked:
        lda HDR+1               ; "PSID" or "RSID"
        cmp #'S'
        beq @psid
@bad:   lda #<msg_bad
        ldx #>msg_bad
        jmp fail
@psid:  lda HDR+9               ; the load address (0: the first 2 data bytes)
        sta ptr
        lda HDR+8
        sta ptr+1
        ora ptr
        bne @addr
        jsr getc
        sta ptr
        jsr getc
        sta ptr+1
@addr:  lda ptr
        sta load_at
        lda ptr+1
        sta load_at+1

; ---- Load the code where it belongs (the menu checked that it fits) ------------
        ldy #0
@byte:  jsr K_READ
        bcc @ok
        cmp #0                  ; the end of the file (A = 0), or an error
        beq @end
        jmp dos_error
@ok:    ldx ptr+1               ; the DOS's pages: parked in banked RAM,
        cpx #$9B                ; at $A000 + (the address - $9B00)
        bcc @store
        cpx #$A0
        bcs @store
        ldx #PARK
        stx RAMBANK             ; (writes to $A000-$BFFF go to that bank's RAM)
        stx parked
        pha
        lda ptr+1
        adc #$A0-$9B            ; (C = 0)
        sta ptr+1
        pla
        sta (ptr),y
        lda ptr+1
        sbc #$A0-$9B-1          ; (C = 0: one more)
        sta ptr+1
        sty RAMBANK             ; (Y = 0: main RAM again)
        bne @next               ; (always: A = the page, $9B-$9F)
@store: sta (ptr),y             ; (into ROM areas: lands in the RAM underneath)
@next:  inc ptr
        bne @byte
        inc ptr+1
        bne @byte
@end:   jsr K_CLOSE

        ; ROMs to switch off while the tune runs: bit 0 BASIC ($A000), bit 1 kernel ($E000)
        lda #0
        sta banks
        lda load_at+1           ; (switching one off that isn't needed does no harm)
        cmp #$C0
        bcs @nobasic
        lda ptr+1
        cmp #$A0
        bcc @nobasic
        lda #1
        sta banks
@nobasic:
        lda parked              ; parked: the bank is read through $A000 (BASIC ROM off),
        beq @noparked           ; and the CPU at full speed for the swaps
        lda #3
        sta SPEED
        ora banks
        sta banks
@noparked:
        lda HDR                 ; RSID: both ROMs off during calls, as with $01 = $35
        cmp #'R'
        bne @notr
        lda #3
        ora banks
        sta banks
        ldx #irq_entry_end - irq_entry - 1
@ent:   lda irq_entry,x         ; the C64 kernel's interrupt entry, at $FF48 (under our
        sta $FF48,x             ; kernel ROM), and the 6502's vector to it: for an
        dex                     ; interrupt that comes while a tune has them on
        bpl @ent
        lda #$48
        sta $FFFE
        lda #$FF
        sta $FFFF
@notr:  lda HDR+12              ; PLAY = 0: an interrupt-driven tune; its handler
        ora HDR+13              ; ends at the C64 kernel's $EA31/$EA7E/$EA81: put
        bne @irqok              ; them in the RAM under our kernel ROM ...
        lda #>fake_irq          ; (PLAY: we act as the interrupt, see fake_irq)
        sta HDR+12
        lda #<fake_irq
        sta HDR+13
        ldx #8
@ea:    lda ea7e,x
        sta $EA7E,x
        dex
        bpl @ea
        lda #$4C                ; $EA31: JMP $EA7E
        sta $EA31
        lda #$7E
        sta $EA32
        lda #$EA
        sta $EA33
        bne @kern               ; ... and switch the kernel ROM off during calls
@irqok: lda ptr+1
        cmp #$E0
        bcc @nokern
@kern:  lda banks
        ora #2
        sta banks
@nokern:
        lda HDR+$77             ; flags: clock (bits 2-3) 10 = NTSC; model (bits 4-5) 10 = 8580
        and #$0C
        cmp #$08
        bne @pal
        lda #$80
        ora banks
        sta banks
@pal:   lda HDR+$77
        and #$30
        cmp #$20
        bne @m6581
        lda #1
        .byte $2C
@m6581: lda #0
        sta model

        lda HDR+11              ; INIT and PLAY addresses, from the header
        sta init_addr
        lda HDR+10
        sta init_addr+1
        ora init_addr           ; (INIT = 0 means: at the load address)
        bne @init
        lda load_at
        sta init_addr
        lda load_at+1
        sta init_addr+1
@init:  lda HDR+13
        sta play_addr
        lda HDR+12
        sta play_addr+1
        lda HDR+17              ; the first song (1..)
        sec
        sbc #1
        sta song
        ldx #$E0                ; the tune's $E0-$FF start as a copy of ours
@zp:    lda $00,x
        sta ZPBUF-$E0,x
        inx
        bne @zp

; ---- Start a song -------------------------------------------------------------
start_song:
        jsr silence
        lda model
        sta SID_MODEL
        lda banks               ; (only the NTSC bit now; the ROMs go off during calls)
        and #$80
        sta BANK
        lda HDR                 ; (RSID: the timer as the C64's kernel leaves it)
        cmp #'R'
        beq @cia
        jsr speed_bit           ; the song's speed: VBI (the screen: 50 Hz) or the CIA timer
        bcs @cia
        jsr frame_beat
        jmp @init
@cia:   lda #$25                ; the C64's default CIA timer: $4025 (the tune may change it;
        ldx #$40                ; NTSC: $4295)
        bit banks
        bpl @set
        lda #$95
        ldx #$42
@set:   jsr set_beat
        lda #0                  ; (no raster interrupt until INIT asks for one)
        sta VID_IEN
        lda #$37                ; the C64's memory switch at $01: BASIC, kernel, I/O on
        sta $01
        lda #$2F
        sta $00
@init:  lda #<init_via
        ldx #>init_via
        jsr call_tune
        lda HDR                 ; RSID: what did INIT set up?
        cmp #'R'
        bne @go
        ldx #>fake_irq          ; its handler at $0314 (the kernel on) ...
        lda $01
        and #2
        bne @vec
        lda #<fake_fffe         ; ... or at $FFFE ($01 = $35: the kernel off)
        ldx #>fake_fffe
        bne @vec2
@vec:   lda #<fake_irq
@vec2:  sta play_addr
        stx play_addr+1
        lda VID_IEN             ; the raster interrupt: once a frame
        lsr
        bcc @go
        jsr frame_beat
@go:    lda TIMER_ICR           ; (forget a beat that came during INIT)
        jsr show_song
        lda VID_FRAME
        sta last_frame
        lda #0
        sta frames
        sta seconds
        sta minutes

; ---- Play: PLAY on every beat; keys; the time --------------------------------------
loop:   lda TIMER_ICR           ; a beat? (reading clears the flag)
        and #1
        beq @keys
        lda #<play_via
        ldx #>play_via
        jsr call_tune
@keys:  jsr K_CHKIN
        bcc @time
        and #$DF                ; (upper case)
        cmp #'N'
        beq next
        cmp #'P'
        beq prev
        cmp #'Q'
        beq quit
        cmp #ESC & $DF
        beq quit
        cmp #CTRL_C
        beq quit
@time:  lda VID_FRAME           ; 60 video frames = a second
        cmp last_frame
        beq loop
        sta last_frame
        inc frames
        lda frames
        cmp #60
        bcc loop
        lda #0
        sta frames
        inc seconds
        lda seconds
        cmp #60
        bcc @show
        lda #0
        sta seconds
        inc minutes
@show:  jsr show_time
        jmp loop

next:   ldx song
        inx
        cpx HDR+15              ; songs (up to 255)
        bcs loop
        stx song
        jmp start_song
prev:   ldx song
        beq loop
        dex
        stx song
        jmp start_song
quit:   jmp leave

; ---- Calling the tune ----------------------------------------------------------
; A/X = the routine to call (init_via / play_via). Swaps in the tune's zero page,
; switches the ROMs it needs off, A = the song number.
call_tune:
        sta jmp_to+1
        stx jmp_to+2
        jsr swap_zp
        lda banks
        sta BANK
        jsr xchg                ; (the tune's bytes for $9B00-$9FFF in, the DOS's out)
        lda song
        ldx #0
        ldy #0
        jsr jmp_to
        sei                     ; (a tune may have switched interrupts on)
        cld                     ; (in case the tune left decimal mode on)
        jsr xchg                ; (and back)
        lda banks               ; ROMs on again (the NTSC bit stays)
        and #$80
        sta BANK
        jmp swap_zp
jmp_to: jmp $FFFF               ; (the address is filled in above)

init_via: jmp (init_addr)
play_via: jmp (play_addr)

; An interrupt, done in software: what the 6502 pushes (a return address, P),
; then what the C64 kernel pushes (A, X, Y), then the jump through $0314. The
; tune's handler ends with RTI (itself, or at $EA81), which lands at irq_back.
fake_irq:
        lda #>irq_back
        pha
        lda #<irq_back
        pha
        php
        pha
        pha
        pha
        jmp (CINV)
irq_back:
        rts
; The same for a handler at the 6502's own vector: the 6502 pushes only these.
fake_fffe:
        lda #>irq_back
        pha
        lda #<irq_back
        pha
        php
        jmp ($FFFE)             ; (the kernel ROM is off during calls: the RAM's vector)

; The C64 kernel's interrupt entry ($FF48): push A, X, Y; jump through $0314
irq_entry:
        pha
        txa
        pha
        tya
        pha
        jmp (CINV)
irq_entry_end:

; Exchange $9B00-$9FFF with the parked bank's $A000-$A4FF (if parked; BASIC ROM off)
xchg:   lda parked
        beq @r
        sta RAMBANK
        lda #$9B
        sta @a+2
        sta @d+2
        lda #$A0
        sta @b+2
        sta @c+2
        ldx #0
@a:     lda $9B00,x
@b:     ldy $A000,x
@c:     sta $A000,x
        tya
@d:     sta $9B00,x
        inx
        bne @a
        inc @a+2
        inc @d+2
        inc @b+2
        inc @c+2
        lda @b+2
        cmp #$A5
        bne @a
        lda #0
        sta RAMBANK
@r:     rts

; The beat = a video frame: PAL 312 lines x 63 clocks = 19656 C64 clocks, NTSC 263 x 65
frame_beat:
        lda #<19655
        ldx #>19655
        bit banks
        bpl set_beat
        lda #<17094
        ldx #>17094
set_beat:                       ; the timer: A/X, started now
        sta TIMER_LO
        stx TIMER_HI
        lda #$11                ; START, LOAD the counter now
        sta TIMER_CRA
        rts

ea7e:   lda $DC0D               ; the C64 kernel's $EA7E: acknowledge the timer ...
        pla                     ; ... $EA81: pull Y, X, A; return from the interrupt
        tay
        pla
        tax
        pla
        rti

swap_zp:                        ; exchange $E0-$FF with ZPBUF (only A, X, Y used)
        ldx #$E0
@loop:  lda $00,x
        ldy ZPBUF-$E0,x
        sta ZPBUF-$E0,x
        tya
        sta $00,x
        inx
        bne @loop
        rts

; C = 1 if the current song uses the CIA timer (speed bit: song 0 = bit 0 of the
; last byte of the 32-bit big-endian SPEED field; songs 32+ use bit 31)
speed_bit:
        lda song
        cmp #31
        bcc @lo
        lda #31
@lo:    tax
        and #7
        tay
        txa
        lsr
        lsr
        lsr                     ; which byte, from the end
        eor #3
        tax
        lda HDR+18,x
@shift: dey
        bmi @bit
        lsr
        jmp @shift
@bit:   lsr                     ; -> C
        rts

silence:
        ldx #$18
        lda #0
@loop:  sta SID,x
        dex
        bpl @loop
        rts

; ---- Messages ------------------------------------------------------------------
show_song:
        lda #<msg_song
        ldx #>msg_song
        jsr K_PUTS
        ldx song
        inx
        txa
        jsr decimal
        lda #'/'
        jsr K_CHROUT
        lda HDR+15
        jsr decimal
        jsr speed_bit
        lda #<msg_vbi
        ldx #>msg_vbi
        bcc @p
        lda #<msg_cia
        ldx #>msg_cia
@p:     jmp K_PUTS

show_time:
        lda #CR
        jsr K_CHROUT
        lda #<msg_time
        ldx #>msg_time
        jsr K_PUTS
        lda minutes
        jsr decimal
        lda #':'
        jsr K_CHROUT
        lda seconds
        jmp decimal2

decimal:                        ; print A (0-255) in decimal, no leading zeros
        ldy #0                  ; (Y = 1: a digit has been printed, print zeros too)
        ldx #100
        jsr dec_digit
dec_tens:
        ldx #10
        jsr dec_digit
        ora #'0'
        jmp K_CHROUT
decimal2:                       ; print A (0-99) as two digits
        ldy #1
        bne dec_tens
dec_digit:
        stx divisor             ; the digit = how often the divisor fits
        ldx #'0'-1
@sub:   inx
        sec
        sbc divisor
        bcs @sub
        adc divisor             ; (one subtraction too many)
        cpx #'0'
        bne @print
        cpy #0
        beq @skip
@print: pha
        txa
        jsr K_CHROUT
        pla
        ldy #1
@skip:  rts

getc:   jsr K_READ              ; a header byte; the end of the file here = a broken file
        bcs @short
        rts
@short: pla
        pla
        lda #<msg_bad
        ldx #>msg_bad
        jmp fail

dos_error:
        jsr K_ERRMSG
fail:   jsr K_PUTS              ; a message; a key: back to the menu
        jsr K_CRLF
        jsr K_CLOSE
        jsr K_CHRIN
        jmp leave

leave:  jsr silence
        lda old_speed
        sta SPEED
        lda #0
        sta TIMER_CRA
        sta SID_MODEL
        sta BANK
        lda #$7F                ; the timer's interrupt off (the tune may have set it)
        sta TIMER_ICR
        lda old_ien             ; the video chip's interrupts and the vector as they were
        sta VID_IEN
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        cli
        lda #MENU_BACK          ; back to the menu (from the card again: the tune may have
        sta MENU_FLAG           ; used its memory), which remembers the tune played
        lda #<menu_path
        ldx #>menu_path
        ldy #0
        jsr K_LOAD
        bcs @basic
        jmp MENU_START
@basic: lda #VC_ON | VC_BLINK   ; (no menu: BASIC, started fresh; the menu had the cursor off)
        sta VID_CURSOR
        jmp BASIC_COLD
menu_path:  .byte "/SIDPLAY.PRG", 0

old_speed: .byte 0
msg_bad:   .byte "?NOT A SID FILE", 0
msg_song:  .byte CR, LF, "  SONG ", 0
msg_vbi:   .byte "  50 HZ", CR, LF, 0
msg_cia:   .byte "  TIMER", CR, LF, 0
msg_time:  .byte "  TIME ", 0


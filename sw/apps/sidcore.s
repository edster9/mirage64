; ============================================================================
; Mirage 64 — SIDPLAY's player: Commodore 64 music on the Mirage 64 (sw/apps/sidcore.s, at $0320)
; ============================================================================
;   RUN "SIDPLAY": the menu (sw/apps/sidplay.s, at $C000) lists /MUSIC. When you
;   choose a tune, the menu does all the work with the card: it shows the title,
;   loads the tune's code into banked RAM (banks 1, 2, ...), saves the DOS's memory
;   ($9B00-$9FFF) and itself ($C000-$CFFF) into bank 9, copies this player to
;   $0320 and jumps here.
;   keys while playing: N next song, P previous song, Q (or Esc, Ctrl+C): back to
;   the menu; Page Up (RESTORE, Day 9) too, even when a tune's INIT never returns
;   (some RSID tunes run the game's own main loop: Ghostbusters, Arkanoid)
;
; A .sid file (the High Voltage SID Collection's format) holds a C64 tune's own
; 6502 code and a header that says where it goes, which routine starts it
; (INIT) and which one plays it (PLAY, 50 times a second). This program:
;
;   1. copies the code where it belongs (from the banked RAM: it may go anywhere
;      from $0800 up, the DOS's memory, the menu's and the RAM under the ROMs included)
;   2. programs the timer at $DC00 (the C64 CIA's): 50 beats a second, or what
;      the tune asks for, and the sound chip's model and clock (PAL/NTSC)
;   3. calls INIT, then PLAY on every beat
;
; While a tune plays, the Mirage 64 is a C64: the 6510 port is on (BANK bit 6,
; Day 9), so the tune switches the ROMs with $01 as on the C64 ($37 all on, $35
; both off), and NOTHING of ours runs but this player.
; It reads the keys and prints straight to the chips (the UART, the keyboard
; controller, the screen through the video chip's port 0), because the kernel
; and its DOS memory are gone until the tune ends. Why: some tunes play sampled
; sound (speech!) with timer 2 ($DD00, Day 9): thousands of NMIs a second, at any
; moment, which must find the tune's code and samples in place, always.
;
; Tunes without a PLAY routine (Phase 10) install their own interrupt handler
; at $0314 (CINV), as on a C64. SIDPLAY plays the part of the interrupt: on
; every beat it does what the 6502 and the C64's kernel do (push a return
; address, the flags, A, X, Y; jump through $0314). The handler ends in the C64
; kernel at $EA31/$EA7E/$EA81: our kernel ROM has the same code there (Day 9).
;
; RSID tunes (Day 8) expect a C64 as its kernel leaves it: $01 = $37, the CIA
; timer interrupting ~60 times a second. INIT then sets up what it wants: the
; VIC-II's raster interrupt ($D01A bit 0: once a frame, 50 Hz), or the timer;
; its handler at $0314, or (ROMs off, $01 = $35) straight in the 6502's vector
; at $FFFE. After INIT, SIDPLAY looks at which, and calls that on every beat.
; NMIs (Day 9) are real ones: through our kernel ROM's JMP ($0318) with $01 =
; $37, or the tune's own vector at $FFFA (RAM) with $35, as on the C64.
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

ZPBUF     = ZP_SAVE             ; the kernel's $E0-$FF while a tune plays
HDR       = LINK_BUF            ; the tune's header (the menu read it here)
STAGE     = 1                   ; the tune's code: banks 1, 2, ... from $A000
SAVED     = 9                   ; the DOS's memory at $A000, the menu at $B000

; Variables: in the free RAM at $0300 (our program fills $0320-$07FF)
load_at   = $0300               ; (2) where the tune's code starts (the menu fills it in)
init_addr = $0302               ; (2) INIT
play_addr = $0304               ; (2) PLAY (0: through the tune's interrupt vector)
banks     = $0306               ; BANK while playing: the 6510 port on, and the NTSC bit
model     = $0307
song      = $0308
last_frame = $0309
frames    = $030A
seconds   = $030B
minutes   = $030C
old_cinv  = $030D               ; (2) the interrupt vector before the tune changed it
old_ien   = $030F               ; the video chip's interrupt enables before
divisor   = $0310               ; (decimal)
MENU_SEL  = $0311               ; the menu's: the tune chosen (kept while a tune plays)
MENU_FLAG = $0312               ; MENU_BACK: the menu was started again by the player
MENU_BACK = $A5
MENU_START = $C000              ; (the menu, sw/apps/sidplay.s)
PALNTSC   = $02A6               ; the C64 kernel's PAL/NTSC flag (ours: a kernel variable)

; our zero page (BASIC's; the tune's once it runs: used only before and after)
fb        = $02                 ; copy: the source bank ...
fs        = $03                 ; (2) ... and address in the window
fd        = $05                 ; (2) the destination
fn        = $07                 ; (2) how many bytes

.segment "LOADADDR"
        .word entry

.segment "CODE"
entry:  jmp start
tune_len:  .word 0              ; (the menu fills it in: how long the tune's code is)

start:  sei                     ; no interrupts while we play: the beat is polled
        cld
        lda CINV
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda NMINV               ; (our kernel's NMI handler: the tune may set its own)
        sta old_nmi
        lda NMINV+1
        sta old_nmi+1
        lda RESTOREV            ; RESTORE (Page Up): back to the menu, whatever the tune does
        sta old_rest
        lda RESTOREV+1
        sta old_rest+1
        lda #<leave
        sta RESTOREV
        lda #>leave
        sta RESTOREV+1
        lda VID_IEN
        sta old_ien
        lda VID_CURSOR_Y        ; where the menu's text ended: we print from there
        sta srow
        lda SCR_COLOR
        sta color
        ldx #$1F                ; the kernel's zero page, kept until the tune ends
@zp:    lda $E0,x
        sta ZPBUF,x
        dex
        bpl @zp

        ; The flags (a v2 header, $7C bytes): clock (bits 2-3) 10 = NTSC; model (bits 4-5) 10 = 8580
        lda #0
        ldx HDR+7               ; (v1: $76 bytes, no flags: PAL, 6581)
        cpx #$7C
        bcc @flags
        lda HDR+$77
@flags: tax
        and #$0C
        cmp #$08
        bne @pal
        lda #$C0                ; NTSC, the 6510 port on
        .byte $2C               ; (BIT abs: skips the next instruction)
@pal:   lda #$40
        sta banks
        lda #$03                ; (while copying: both ROMs off, the window readable)
        sta BANK
        lda PALNTSC             ; the C64 kernel's PAL/NTSC flag, which tunes read (1 = PAL):
        sta old_pal             ; here one of our kernel's variables, kept until the end
        ldx #1
        bit banks
        bpl @pal1
        dex
@pal1:  stx PALNTSC
        txa
        and #$30
        cmp #$20
        bne @m6581
        lda #1
        .byte $2C
@m6581: lda #0
        sta model

        ; The tune's code: from the banked RAM to where it belongs
        lda #STAGE
        sta fb
        lda #$00
        sta fs
        lda #$A0
        sta fs+1
        lda load_at
        sta fd
        lda load_at+1
        sta fd+1
        lda tune_len
        sta fn
        lda tune_len+1
        sta fn+1
        jsr fetch
        lda banks               ; the 6510 port on: from now on $01 switches the ROMs
        sta BANK

        ; PSID: $01 so the tune sees its code (as the C64's players do): under the
        ; kernel ROM $35, under BASIC's $36, else $37 (RSID tunes: always $37)
        ldx #$37
        lda HDR
        cmp #'R'
        beq @port
        clc
        lda load_at             ; the last page: load_at + tune_len - 1
        adc tune_len
        tay                     ; (low byte, for the -1)
        lda load_at+1
        adc tune_len+1
        cpy #0                  ; (the -1: borrows from the high byte when the low one is 0)
        bne @hi
        sec
        sbc #1
@hi:    cmp #$E0
        bcc @basic
        ldx #$35
        bne @port
@basic: cmp #$A0
        bcc @port
        lda load_at+1
        cmp #$C0
        bcs @port
        ldx #$36
@port:  stx port01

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
        ora play_addr           ; PLAY = 0: an interrupt-driven tune: we act as the interrupt
        bne @play
        lda #<fake_irq
        sta play_addr
        lda #>fake_irq
        sta play_addr+1
@play:  lda HDR+17              ; the first song (1..)
        sec
        sbc #1
        sta song

; ---- Start a song -------------------------------------------------------------
start_song:
        jsr silence
        lda model
        sta SID_MODEL
        lda #$7F                ; timer 2 (NMI) stopped, as the C64's kernel leaves it
        sta CIA2_ICR
        lda #0
        sta CIA2_CRA
        sta CIA2_CRB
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
@init:  lda port01              ; the C64's memory switch at $01 (the 6510 port: our ROMs too)
        sta $01
        lda #$2F
        sta $00
        lda #<init_via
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
        lda VID_IEN             ; a tune on the raster interrupt: its handler looks for the
        lsr                     ; raster flag ($D019), which our screen sets at its own rate
        bcc @call               ; (59.5 a second on the board): we play the VIC-II's part and
        lda #1                  ; raise it on our beat, or a beat would be skipped now and then
        sta VID_ISRSET
@call:  lda #<play_via
        ldx #>play_via
        jsr call_tune
@keys:  jsr getkey
        beq @time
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

; ---- The keys, from the chips themselves (the kernel is off) ----------------------
; -> A = the key (letters in upper case), Z set: none
getkey: bit UART_STATUS         ; the serial port first
        bpl @kbd
        lda UART_DATA
        and #$DF
        rts
@kbd:   lda KBD_STATUS          ; the keyboard: an event waiting?
        bpl @none
        ldx KBD_CODE
        lda KBD_EVENT
        sta KBD_EVENT           ; (writing removes it)
        lsr                     ; a key going down?
        bcc @none
        ldy #3
@find:  txa
        cmp hid,y
        beq @hit
        dey
        bpl @find
@none:  lda #0
        rts
@hit:   lda hid_key,y
        rts
hid:     .byte 17, 19, 20, 41   ; USB key numbers: N, P, Q, Esc
hid_key: .byte 'N', 'P', 'Q', ESC & $DF

; ---- Calling the tune ----------------------------------------------------------
; A/X = the routine to call (init_via / play_via); A = the song number.
call_tune:
        sta jmp_to+1
        stx jmp_to+2
        lda song
        ldx #0
        ldy #0
        jsr jmp_to
        sei                     ; (a tune may have switched interrupts on)
        cld                     ; (in case the tune left decimal mode on)
        rts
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
        lda $01                 ; (the kernel ROM there now: its vector is the C64 kernel's
        and #2                  ; entry, which needs a real interrupt's flags: go the same way)
        bne fake_irq
        lda #>irq_back
        pha
        lda #<irq_back
        pha
        php
        jmp ($FFFE)

; Copy fn bytes from bank fb, address fs (in the window $A000-$BFFF, on into the
; next bank) to fd. The BASIC ROM is off (the window shows banked RAM to reads).
fetch:  ldy #0
@loop:  lda fn
        ora fn+1
        beq @r
        ldx fb
        stx RAMBANK
        lda (fs),y
        sty RAMBANK             ; (Y = 0: main RAM, also under the window)
        sta (fd),y
        inc fd
        bne @s
        inc fd+1
@s:     inc fs
        bne @n
        inc fs+1
        lda fs+1
        cmp #$C0
        bne @n
        lda #$A0                ; the end of the window: the next bank
        sta fs+1
        inc fb
@n:     lda fn
        bne @d
        dec fn+1
@d:     dec fn
        jmp @loop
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

; ---- Messages: to the serial port and the screen, ourselves ------------------------
show_song:
        lda #<msg_song
        ldx #>msg_song
        jsr puts
        ldx song
        inx
        txa
        jsr decimal
        lda #'/'
        jsr out
        lda HDR+15
        jsr decimal
        jsr speed_bit
        lda #<msg_vbi
        ldx #>msg_vbi
        bcc @p
        lda #<msg_cia
        ldx #>msg_cia
@p:     jmp puts

show_time:
        lda #<msg_time
        ldx #>msg_time
        jsr puts
        lda minutes
        jsr decimal
        lda #':'
        jsr out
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
        jmp out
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
        jsr out
        pla
        ldy #1
@skip:  rts

puts:   sta @l+1                ; the 0-terminated text at A/X
        stx @l+2
        ldx #0
@l:     lda $FFFF,x
        beq @r
        jsr out
        inx
        bne @l
@r:     rts

out:    bit UART_STATUS         ; A: to the serial port ...
        bvc out
        sta UART_DATA
        cmp #CR                 ; ... and the screen (CR: column 0, LF: the next row)
        bne @lf
        lda #0
        sta scol
        rts
@lf:    cmp #LF
        bne @ch
        inc srow
        rts
@ch:    pha
        lda scol
        asl
        sta VID_ADDR_L
        lda srow
        sta VID_ADDR_M
        lda #VID_INCR_1
        sta VID_ADDR_H
        pla
        sta VID_DATA
        pha
        lda color
        sta VID_DATA
        inc scol
        pla
        rts

; ---- Back to the menu ------------------------------------------------------------
leave:  jsr silence
        lda #0
        sta TIMER_CRA           ; the timers stopped, their interrupts off
        sta TIMER_CRB
        sta CIA2_CRA
        sta CIA2_CRB
        sta SID_MODEL
        lda #$7F
        sta TIMER_ICR
        sta CIA2_ICR
        lda #$03                ; (the 6510 port off; both ROMs off: the window readable)
        sta BANK
        lda #SAVED              ; the DOS's memory and the menu back from bank 9
        sta fb
        lda #$00
        sta fs
        sta fd
        sta fn
        lda #$A0
        sta fs+1
        lda #$9B
        sta fd+1
        lda #$05
        sta fn+1
        jsr fetch               ; $A000-$A4FF -> $9B00-$9FFF
        lda #SAVED
        sta fb
        lda #$B0
        sta fs+1
        lda #$C0
        sta fd+1
        lda #$10
        sta fn+1
        jsr fetch               ; $B000-$BFFF -> $C000-$CFFF
        ldx #$1F                ; the kernel's zero page
@zp:    lda ZPBUF,x
        sta $E0,x
        dex
        bpl @zp
        lda #0
        sta BANK                ; the ROMs on again
        sta RAMBANK
        lda old_ien             ; the video chip's interrupts and the vectors as they were
        sta VID_IEN
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        lda old_nmi
        sta NMINV
        lda old_nmi+1
        sta NMINV+1
        lda old_pal
        sta PALNTSC
        lda old_rest
        sta RESTOREV
        lda old_rest+1
        sta RESTOREV+1
        cli
        lda #MENU_BACK          ; back to the menu, which remembers the tune played
        sta MENU_FLAG
        jmp MENU_START

old_nmi:   .word 0
old_rest:  .word 0
old_pal:   .byte 0
port01:    .byte 0
srow:      .byte 0
scol:      .byte 0
color:     .byte 0
msg_song:  .byte CR, LF, "  SONG ", 0
msg_vbi:   .byte "  50 HZ", CR, LF, 0
msg_cia:   .byte "  TIMER", CR, LF, 0
msg_time:  .byte CR, "  TIME ", 0

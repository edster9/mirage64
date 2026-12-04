; ============================================================================
; Mirage 64 — "First Light", a demo tune for the sound chip (sw/music/demo.s)
; ============================================================================
; An original tune, built straight into a .sid file (make music ->
; build/music/demo.sid): the format of the High Voltage SID Collection, so it
; plays on our SIDPLAY, on a real C64, and in any SID player.
;
; A .sid file is a header (title, author, where the code goes, which routine
; starts the tune, which one plays it) and a little 6502 program. A player
; calls INIT once, then PLAY 50 times a second. Everything else is up to the
; tune: this one is a small "sequencer" that reads its notes from tables.
;
;   voice 1  lead: pulse wave, its width slowly sweeping ("pulse width modulation")
;   voice 2  bass: sawtooth through the resonant low-pass filter, cutoff sweeping
;   voice 3  drums: kick (a triangle sliding down), snare and hi-hat (noise)
;
; Chords (one bar each): Am  F  C  G  Am  F  G  E, then again.
;
; Built twice: demo.sid as above, and (sw/music/demo_irq.s, IRQ_STYLE) the way
; many C64 tunes work instead: no PLAY routine (0 in the header); INIT starts
; the CIA timer and installs an interrupt handler at $0314 that calls PLAY.
; ============================================================================
.setcpu "6502"

SID     = $D400
SPEED   = 6                     ; frames per step: 16th notes at 125 BPM (50 Hz)

; ---- The PSID header (big-endian numbers: .dbyt) ----------------------------
.segment "HEADER"
        .byte "PSID"
        .dbyt 2                 ; version
        .dbyt $7C               ; where the data starts
        .dbyt 0                 ; load address: the first 2 bytes of the data
        .dbyt init              ; INIT (A = song number - 1)
.ifdef IRQ_STYLE
        .dbyt 0                 ; PLAY: none, INIT installs an interrupt handler
        .dbyt 1                 ; songs
        .dbyt 1                 ; the first song
        .dword 1                ; speed: song 1 uses the CIA timer
name:   .byte "First Light (interrupt)"
.else
        .dbyt play              ; PLAY (50 times a second)
        .dbyt 1                 ; songs
        .dbyt 1                 ; the first song
        .dword 0                ; speed: bit per song, 0 = the screen's 50 Hz ("VBI")
name:   .byte "First Light"
.endif
        .res 32 - (* - name)
author: .byte "Mirage 64 project"
        .res 32 - (* - author)
rel:    .byte "2026"
        .res 32 - (* - rel)
        .dbyt $0014             ; flags: PAL (bits 2-3 = 01), 6581 (bits 4-5 = 01)
        .byte 0, 0              ; (relocation: none)
        .dbyt 0                 ; (second SID: none)
        .word $1000             ; the load address (little-endian, like a .prg)

; ---- The tune ---------------------------------------------------------------
.segment "CODE"
init:   ldx #$18                ; silence: every register 0
        lda #0
@clr:   sta SID,x
        dex
        bpl @clr
        sta step
        sta bar
        sta drum
        lda #1
        sta frames              ; the first step comes at once
        lda #$09                ; lead: attack 0, decay 9 | sustain 10, release 8
        sta SID+5
        lda #$A8
        sta SID+6
        lda #$08                ; bass: attack 0, decay 8 | sustain 8, release 6
        sta SID+12
        lda #$86
        sta SID+13
        lda #$00
        sta pw
        lda #$06
        sta pw+1                ; pulse width $600 (37%)
        lda #$30
        sta cutoff
        lda #$F2                ; resonance 15, voice 2 through the filter
        sta SID+$17
        lda #$1F                ; low-pass, volume 15
        sta SID+$18
.ifdef IRQ_STYLE
        lda #<irq               ; our interrupt handler
        sta $0314
        lda #>irq
        sta $0315
        lda #<19655             ; the CIA timer: 50 times a second (PAL)
        sta $DC04
        lda #>19655
        sta $DC05
        lda #$81                ; ... it interrupts when it runs out
        sta $DC0D
        lda #$11                ; ... START, LOAD
        sta $DC0E
.endif
        rts

.ifdef IRQ_STYLE
irq:    jsr play                ; the C64 way: do our work, then continue
        jmp $EA31               ; with the kernel's own interrupt routine
.endif

play:   jsr effects
        jsr drum_frame
        dec frames
        lda frames
        cmp #1
        bne @notlast
        jsr gate_off_next       ; the step's last frame: let the next notes start fresh
@notlast:
        lda frames
        beq @step
        rts
@step:  lda #SPEED
        sta frames
        jsr do_lead
        jsr do_bass
        jsr do_drums
        inc step
        lda step
        cmp #16
        bne @done
        lda #0
        sta step
        lda bar
        clc
        adc #1
        and #7
        sta bar
@done:  rts

; ---- Every frame: the pulse width and the filter sweep -------------------------
effects:
        lda pw                  ; pulse width += / -= $18, between $300 and $D00
        clc
        adc pw_step
        sta pw
        lda pw+1
        adc pw_step+1
        sta pw+1
        cmp #$0D
        bcs @down
        cmp #$03
        bcs @pwok
        lda #$18                ; below $300: up again
        sta pw_step
        lda #0
        sta pw_step+1
        beq @pwok
@down:  lda #$E8                ; -$18
        sta pw_step
        lda #$FF
        sta pw_step+1
@pwok:  lda pw
        sta SID+2
        lda pw+1
        sta SID+3
        lda cutoff              ; the bass filter opens and closes: $18 ... $70
        clc
        adc cut_step
        sta cutoff
        cmp #$70
        bcc @c1
        lda #$FF
        sta cut_step
@c1:    lda cutoff
        cmp #$18
        bcs @c2
        lda #1
        sta cut_step
@c2:    lda cutoff
        sta SID+$16
        rts

; ---- The lead: 16 steps per bar; 0 = hold, 1 = release, else a note ------------
do_lead:
        jsr bar_step            ; X = bar * 16 + step
        lda lead,x
        beq @hold
        cmp #1
        beq @rest
        jsr note_freq
        sta SID+1
        sty SID+0
        lda #$41                ; pulse + gate
        sta SID+4
@hold:  rts
@rest:  lda #$40
        sta SID+4
        rts

; ---- The bass: the bar's root, rhythm from bass_rhythm (0 -, 1 root, 2 octave up) ---
do_bass:
        ldx step
        lda bass_rhythm,x
        beq @hold
        ldx bar
        cmp #2
        lda bass_root,x
        bcc @root
        clc
        adc #12
@root:  jsr note_freq
        sta SID+8
        sty SID+7
        lda #$21                ; sawtooth + gate
        sta SID+11
@hold:  rts

; Before the next step: gate off a voice whose next step starts a new note
; (an envelope only restarts from a gate 0 -> 1).
gate_off_next:
        ldx step
        inx
        cpx #16
        bcc @same
        ldx #0
@same:  lda bass_rhythm,x
        beq @lead
        lda #$20
        sta SID+11
@lead:  stx tmp
        lda bar
        ldy tmp
        bne @inbar
        clc                     ; (the next step is in the next bar)
        adc #1
        and #7
@inbar: asl
        asl
        asl
        asl
        clc
        adc tmp
        tax
        lda lead,x
        cmp #2
        bcc @done
        lda #$40
        sta SID+4
@done:  rts

; ---- Drums on voice 3: each one is 4 frames of (control, frequency) -------------
do_drums:
        ldx step
        lda bar
        cmp #7
        bne @normal
        lda drums_fill,x        ; the last bar: a fill
        jmp @got
@normal:
        lda drums,x
@got:   beq @none
        sta drum
        lda #0
        sta drum_f
        ldx drum
        lda drum_ad-1,x
        sta SID+19
        lda #0
        sta SID+20
@none:  rts

drum_frame:
        lda drum
        beq @off
        asl                     ; index = (drum - 1) * 4 + frame
        asl
        sec
        sbc #4
        clc
        adc drum_f
        tax
        lda drum_hi,x
        sta SID+15
        lda #0
        sta SID+14
        lda drum_ctrl,x
        sta SID+18
        inc drum_f
        lda drum_f
        cmp #4
        bcc @off
        lda #0
        sta drum
@off:   rts

; X = bar * 16 + step
bar_step:
        lda bar
        asl
        asl
        asl
        asl
        clc
        adc step
        tax
        rts

; A = a note (MIDI number, 24 = C1) -> A = frequency high byte, Y = low byte
note_freq:
        sec
        sbc #24
        tax
        ldy freq_lo,x
        lda freq_hi,x
        rts

; ---- The music --------------------------------------------------------------
; Notes are MIDI numbers: 60 = C4 (middle C), 69 = A4 (440 Hz).
C4 = 60
D4 = 62
E4 = 64
F4 = 65
G4 = 67
A4 = 69
B4 = 71
C5 = 72
D5 = 74
E5 = 76
F5 = 77
G5 = 79
GS5 = 80
A5 = 81
B5 = 83
C6 = 84
__ = 0                          ; hold
RR = 1                          ; release

lead:   .byte E5, __, __, __, A5, __, __, __, G5, __, E5, __, C5, __, D5, __     ; Am
        .byte C5, __, __, __, __, __, A4, __, C5, __, F5, __, E5, __, C5, __     ; F
        .byte E5, __, __, __, G5, __, __, __, C6, __, B5, __, G5, __, E5, __     ; C
        .byte D5, __, __, __, __, __, B4, __, D5, __, G5, __, __, __, RR, __     ; G
        .byte A5, __, __, __, G5, __, E5, __, A5, __, __, __, B5, __, C6, __     ; Am
        .byte A5, __, __, __, __, __, F5, __, A5, __, C6, __, A5, __, F5, __     ; F
        .byte G5, __, __, __, D5, __, G5, __, B5, __, __, __, A5, __, G5, __     ; G
        .byte GS5, __, __, __, __, __, __, __, E5, __, __, __, B4, __, RR, __    ; E

bass_root:
        .byte 45, 41, 48, 43, 45, 41, 43, 40                                     ; A2 F2 C3 G2 A2 F2 G2 E2
bass_rhythm:
        .byte 1, 0, 2, 0, 1, 1, 2, 0, 1, 0, 2, 0, 1, 2, 1, 2

; 0 -, 1 kick, 2 snare, 3 hi-hat
drums:      .byte 1, 0, 3, 0, 2, 0, 3, 0, 1, 0, 1, 3, 2, 0, 3, 3
drums_fill: .byte 1, 0, 3, 0, 2, 0, 3, 2, 1, 2, 2, 0, 2, 2, 2, 2

drum_ad:   .byte $0A, $0A, $04                   ; attack | decay (sustain, release 0)
drum_ctrl: .byte $11, $11, $11, $10              ; kick: triangle, sliding down
           .byte $81, $81, $81, $80              ; snare: noise
           .byte $81, $80, $80, $80              ; hi-hat: noise, short and high
drum_hi:   .byte $18, $0E, $08, $05
           .byte $1C, $18, $14, $14
           .byte $F0, $F0, $F0, $F0

; Frequency register values for C1 ... B6 on the PAL C64 clock (985,248 Hz):
; FREQ = Hz * 16777216 / 985248  (A4 = 440 Hz -> 7493)
freq_lo:
        .byte $2D, $4E, $71, $96, $BE, $E7, $14, $42, $74, $A9, $E0, $1B
        .byte $5A, $9C, $E2, $2D, $7B, $CF, $27, $85, $E8, $51, $C1, $37
        .byte $B4, $38, $C4, $59, $F7, $9D, $4E, $0A, $D0, $A2, $81, $6D
        .byte $67, $70, $89, $B2, $ED, $3B, $9C, $13, $A0, $45, $02, $DA
        .byte $CE, $E0, $11, $64, $DA, $76, $39, $26, $40, $89, $04, $B4
        .byte $9C, $C0, $23, $C8, $B4, $EB, $72, $4C, $80, $12, $08, $68
freq_hi:
        .byte $02, $02, $02, $02, $02, $02, $03, $03, $03, $03, $03, $04
        .byte $04, $04, $04, $05, $05, $05, $06, $06, $06, $07, $07, $08
        .byte $08, $09, $09, $0A, $0A, $0B, $0C, $0D, $0D, $0E, $0F, $10
        .byte $11, $12, $13, $14, $15, $17, $18, $1A, $1B, $1D, $1F, $20
        .byte $22, $24, $27, $29, $2B, $2E, $31, $34, $37, $3A, $3E, $41
        .byte $45, $49, $4E, $52, $57, $5C, $62, $68, $6E, $75, $7C, $83

; ---- Variables --------------------------------------------------------------
frames:   .byte 0
step:     .byte 0
bar:      .byte 0
tmp:      .byte 0
pw:       .word 0
pw_step:  .word $0018
cutoff:   .byte 0
cut_step: .byte 1
drum:     .byte 0
drum_f:   .byte 0

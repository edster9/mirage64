; ============================================================================
; Mirage 64 — "Sampled Sound", a test of 4-bit samples through the NMI (sw/music/digi.s)
; ============================================================================
; How C64 games talk ("Ghostbusters!"): not with the sound chip's voices but
; with its VOLUME register. The 6581 has a DC offset in its mixer, so every
; write to the volume ($D418, bits 3-0) moves the output up or down: write the
; samples of a sound there, fast and steadily, and you hear the sound (4 bits:
; rough, but clearly speech). The steady beat comes from the C64's second
; timer chip (CIA 2, $DD00), which raises the NMI: the interrupt that can't
; be switched off, so nothing delays a sample.
;
; Here the "sound" is one wave of a sine, 16 samples, played 8,010 times a
; second (timer A, latch 122: 985,248 / 123): a 500 Hz tone. INIT sets it all
; up; PLAY has nothing to do. The NMI comes through our kernel (Day 9): its
; vector at $FFFA -> JMP ($0318) -> the handler below, as on a C64.
; (make test-sound measures the tone at the audio pins.)
; ============================================================================
.setcpu "6502"

SID     = $D400
CIA2    = $DD00
NMINV   = $0318
LATCH   = 122                   ; 985,248 / (122 + 1) = 8,010 samples a second

; ---- The PSID header (big-endian numbers: .dbyt) ----------------------------
.segment "HEADER"
        .byte "PSID"
        .dbyt 2                 ; version
        .dbyt $7C               ; where the data starts
        .dbyt 0                 ; load address: the first 2 bytes of the data
        .dbyt init              ; INIT
        .dbyt play              ; PLAY (nothing to do: the NMI plays)
        .dbyt 1                 ; songs
        .dbyt 1                 ; the first song
        .dword 0                ; speed: 50 Hz
name:   .byte "Sampled Sound"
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
init:   ldx #$18                ; the voices silent: only the volume will move
        lda #0
@clr:   sta SID,x
        dex
        bpl @clr
        sta pos
        lda #<nmi               ; the NMI handler, through the kernel's vector
        sta NMINV
        lda #>nmi
        sta NMINV+1
        lda #<LATCH             ; timer A of CIA 2: one sample per run-out
        sta CIA2+4
        lda #>LATCH
        sta CIA2+5
        lda #$81                ; its run-outs raise the NMI
        sta CIA2+13
        lda #$11                ; START, LOAD
        sta CIA2+14
play:   rts

; One sample per NMI: the next 4-bit value into the volume register
nmi:    pha
        txa
        pha
        ldx pos
        lda wave,x
        sta SID+$18
        inx
        txa
        and #15
        sta pos
        lda CIA2+13             ; acknowledge (reading does): the next run-out raises it again
        pla
        tax
        pla
        rti

pos:    .byte 0
wave:   .byte 8, 11, 13, 15, 15, 15, 13, 11, 8, 5, 3, 1, 1, 1, 3, 5   ; one sine wave, 4 bits

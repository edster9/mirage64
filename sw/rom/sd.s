; ============================================================================
; Mirage 64 — SD card driver (sw/rom/sd.s)
; ============================================================================
; Talks to an SD card through the SPI controller at $D500. Everything above
; this (the FAT32 filesystem) only asks for 512-byte BLOCKS by number:
;
;   sd_init    wake the card up and switch it to SPI mode
;   sd_read    read block `blk` (4 bytes, block number) into (dptr)
;   sd_write   write (dptr) to block `blk`
;
; On an error they don't return: they jump to dos_fail (in dos.s), which
; unwinds to whoever called the DOS, with C = 1 and A = the error code.
;
; How an SD card starts in SPI mode (from the SD "Physical Layer" spec):
;   1. 74+ clock pulses with CS high (the card wakes up), slow clock (<400 kHz)
;   2. CMD0  -> R1 = $01 ("idle"): the card is now in SPI mode
;   3. CMD8 $1AA -> "I can do 2.7-3.6 V" (a v2 card echoes $AA)
;   4. CMD55 + ACMD41 (HCS bit set), again and again, until R1 = $00 ("ready")
;   5. CMD58 -> the OCR register; its CCS bit says SDHC (blocks are numbered)
;      or SDSC (old cards: byte addresses, so block * 512)
;   6. full speed (12.6 MHz)
; ============================================================================

.setcpu "6502"
.macpack longbranch             ; jne/jeq: branch anywhere (short when it can be)
.include "mirage64.inc"

.export sd_init, sd_read, sd_write
.exportzp dptr
.import dos_fail, blk           ; (blk lives with the DOS's variables)

.segment "KZP": zeropage
dptr:   .res 2                  ; where a block is read to / written from

.segment "KBSS"
arg:    .res 4                  ; a command's 32-bit argument
sd_hc:  .res 1                  ; $40 = SDHC (block numbers), 0 = SDSC (byte addresses)
tries:  .res 2

.segment "KERNEL"

; ---- One byte each way: A out, A in ----------------------------------------
spi:    sta SPI_DATA
@wait:  bit SPI_STATUS          ; N = busy
        bmi @wait
        lda SPI_DATA
        rts
spi_ff: lda #$FF                ; (to receive, send $FF)
        bne spi

; Let go of the card (CS high), then one more byte so it releases MISO.
deselect:
        lda #0                  ; fast clock, CS off
        sta SPI_CTRL
        jsr spi_ff
        clc
        rts

; ---- A command: A = command number, arg = argument, X = CRC -> A = R1 ------
; (Only CMD0 and CMD8 need a correct CRC; SD cards ignore it in SPI mode after that.)
cmd:    pha
        jsr spi_ff              ; a byte of breathing space
        pla
        ora #$40                ; 01cccccc
        jsr spi
        lda arg+3               ; the argument, most significant byte first
        jsr spi
        lda arg+2
        jsr spi
        lda arg+1
        jsr spi
        lda arg
        jsr spi
        txa
        jsr spi
        ldx #10                 ; the answer comes within 8 bytes
@r:     jsr spi_ff
        bpl @done               ; R1 always has bit 7 = 0
        dex
        bne @r
@done:  rts

clear_arg:
        lda #0
        sta arg
        sta arg+1
        sta arg+2
        sta arg+3
        rts

fail_card:
        jsr deselect
        lda #ERR_CARD
        jmp dos_fail

; ---- Start the card ----------------------------------------------------------
sd_init:
        bit SPI_STATUS          ; V = bit 6 = no card
        bvc @card
        lda #ERR_NOCARD
        jmp dos_fail
@card:  lda #SPI_SLOW           ; slow clock, CS off: 80 wake-up pulses
        sta SPI_CTRL
        ldy #10
@wake:  jsr spi_ff
        dey
        bne @wake
        lda #SPI_SLOW | SPI_CS
        sta SPI_CTRL
        jsr clear_arg
        lda #0                  ; CMD0: go idle (= SPI mode)
        ldx #$95
        jsr cmd
        cmp #$01
        jne fail_card
        lda #$AA                ; CMD8 $1AA: voltage check
        sta arg
        lda #$01
        sta arg+1
        lda #8
        ldx #$87
        jsr cmd
        ldy #4                  ; (its 4 extra bytes: not needed)
@r7:    jsr spi_ff
        dey
        bne @r7
        lda #0
        sta tries
        lda #8                  ; up to 8 x 256 tries (a real card may take ~1 s)
        sta tries+1
@acmd:  jsr clear_arg
        lda #55                 ; CMD55: an app command follows
        ldx #$01
        jsr cmd
        lda #$40                ; ACMD41, HCS: "I can do SDHC"
        sta arg+3
        lda #41
        ldx #$01
        jsr cmd
        beq @ready              ; R1 = 0: started
        dec tries
        bne @acmd
        dec tries+1
        bne @acmd
        jeq fail_card
@ready: jsr clear_arg
        lda #58                 ; CMD58: read the OCR
        ldx #$01
        jsr cmd
        jne fail_card
        jsr spi_ff
        and #$40                ; CCS: SDHC?
        sta sd_hc
        jsr spi_ff
        jsr spi_ff
        jsr spi_ff
        lda sd_hc
        bne @fast
        lda #$02                ; SDSC: CMD16, 512-byte blocks
        sta arg+1
        lda #16
        ldx #$01
        jsr cmd
        jne fail_card
@fast:  lda #SPI_CS             ; full speed
        sta SPI_CTRL
        jmp deselect

; ---- The address for block `blk`: SDHC = the block number, SDSC = * 512 -------
block_arg:
        ldx #3
@copy:  lda blk,x
        sta arg,x
        dex
        bpl @copy
        lda sd_hc
        bne @sel
        lda arg+2               ; * 256 ...
        sta arg+3
        lda arg+1
        sta arg+2
        lda arg
        sta arg+1
        lda #0
        sta arg
        asl arg+1               ; ... * 2
        rol arg+2
        rol arg+3
@sel:   lda #SPI_CS
        sta SPI_CTRL
        rts

; Wait while the card answers $FF (reading) or $00 (busy writing): up to 65536 bytes.
; X = the value to wait past. -> A = the first other byte.
wait_not:
        stx tries
        lda #0
        sta tries+1
        tay
@w:     jsr spi_ff
        cmp tries
        bne @got
        dey
        bne @w
        dec tries+1
        bne @w
        pla                     ; (gave up: drop our return address)
        pla
        jmp fail_card
@got:   rts

; ---- Read block `blk` into (dptr) ----------------------------------------------
sd_read:
        jsr block_arg
        lda #17                 ; CMD17: read one block
        ldx #$01
        jsr cmd
        jne fail_card
        ldx #$FF                ; wait for the start token ($FE)
        jsr wait_not
        cmp #$FE
        jne fail_card
        ldy #0
@p1:    jsr spi_ff              ; 512 bytes: two pages
        sta (dptr),y
        iny
        bne @p1
        inc dptr+1
@p2:    jsr spi_ff
        sta (dptr),y
        iny
        bne @p2
        dec dptr+1
        jsr spi_ff              ; 2 CRC bytes
        jsr spi_ff
        jmp deselect

; ---- Write (dptr) to block `blk` --------------------------------------------
sd_write:
        jsr block_arg
        lda #24                 ; CMD24: write one block
        ldx #$01
        jsr cmd
        jne fail_card
        jsr spi_ff
        lda #$FE                ; start token
        jsr spi
        ldy #0
@p1:    lda (dptr),y
        jsr spi
        iny
        bne @p1
        inc dptr+1
@p2:    lda (dptr),y
        jsr spi
        iny
        bne @p2
        dec dptr+1
        jsr spi_ff              ; CRC (not checked)
        jsr spi_ff
        jsr spi_ff              ; the data response: xxx0 0101 = accepted
        and #$1F
        cmp #$05
        jne fail_card
        ldx #$00                ; busy while it programs the flash: wait
        jsr wait_not
        jmp deselect

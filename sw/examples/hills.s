; ============================================================================
; Mirage 64 — HILLS: layers, scrolling and interrupts together (sw/examples/hills.s)
; ============================================================================
; Built by `make examples` into build/examples/hills.prg (at $C000). On the lab
; bench's SD card as HILLS.PRG:
;
;     RUN "HILLS"       a landscape scrolls behind the text: clouds, mountains,
;                       hills, each band at its own speed ("parallax"). BASIC
;                       goes on in front of it.
;     RUN "HILLS"       again: off
;
; What it shows (lesson 10b):
;   - LAYER 0 in TILE mode: 4 bits per pixel, 8x8 tiles, pixels doubled both ways
;     (320x240), a map 64 tiles wide (512 pixels: it wraps around seamlessly).
;   - The program DRAWS ITS OWN TILES: the mountains' and hills' outlines come
;     from sine waves; every 8x8 piece of an outline becomes a tile, pieces of
;     one color share a "solid" tile. No picture files.
;   - LAYER 1 (the text) in front, with color 0 (transparent) as its background.
;   - RASTER INTERRUPTS split the screen: at each band's first line, layer 0's
;     HSCROLL is changed, so each band scrolls at its own speed; on the way down
;     the BACKDROP color (the sky behind everything) gets lighter.
;   - VSYNC: the picture is finished: move everything on.
;
; A layer draws each line ONE LINE AHEAD, so a change to its scroll must come
; before the line before is drawn: the interrupts come one line early.
;
; One raster demo at a time: turn BARS off before starting HILLS (both live at
; $C000 and both use the raster interrupt).
; ============================================================================
.setcpu "6502"
.include "mirage64.inc"

MAP      = $4000                ; layer 0's map: video address $04000 (MAPBASE 32), 64 x 32 tiles
TILES    = $8000                ; its tiles: $08000 (TILEBASE 64), 32 bytes each
SKY      = 32                   ; the sky's shades: palette entries 32..41
NEV      = 10                   ; raster events per picture

; Variables: outside the file (RUN "HILLS" again reloads the file while it runs)
VARS      = $CC00
old_cinv  = VARS                ; (2)
old_speed = VARS+2
old_scr   = VARS+3
next_tile = VARS+4              ; (2) the next free tile number
event     = VARS+6              ; the next raster event (0..NEV)
pos       = VARS+7              ; 3 bands x 3 bytes: fraction, pixel (low), pixel (high)
hbuf      = VARS+16             ; 8 heights: the outline over the tile column being made
tbuf      = VARS+24             ; 32 bytes: the tile being made
col       = VARS+56
row       = VARS+57
band      = VARS+58             ; 0 mountains, 1 hills
rows      = VARS+59
first     = VARS+60
ytop      = VARS+61
uni       = VARS+62             ; the tile's color if all its pixels have it; $FF if not
tmp       = VARS+63
xlo       = VARS+64
xhi       = VARS+65
yy        = VARS+66
first_v   = VARS+67
pal_save  = VARS+80             ; (52) palette entries 16..41 as they were

.segment "LOADADDR"
        .word start

.segment "CODE"
start:  lda CINV                ; already on? then off
        cmp #<hills_irq
        bne on
        lda CINV+1
        cmp #>hills_irq
        bne on
        jmp off

; ---- On: make the tiles and the map, set up the layers, start the interrupts --------
on:     lda SPEED               ; full speed (the raster interrupts need it, see BARS)
        sta old_speed
        lda #3
        sta SPEED
        lda SCR_COLOR
        sta old_scr
        lda #$20                ; save palette entries 16..41 ($1F020, 52 bytes) ...
        jsr pal_point
        ldx #0
@save:  lda VID_DATA
        sta pal_save,x
        inx
        cpx #52
        bne @save
        lda #$22                ; ... and put ours in: entries 17..22, then 32..41
        jsr pal_point
        ldx #0
@pal1:  lda colors,x
        sta VID_DATA
        inx
        cpx #12
        bne @pal1
        lda #$40
        jsr pal_point
        ldx #0
@pal2:  lda sky,x
        sta VID_DATA
        inx
        cpx #20
        bne @pal2

        ; the map: all tile 0 (empty) to begin with
        lda #<MAP
        ldx #>MAP
        ldy #VID_INCR_1
        jsr port0
        ldx #16                 ; 16 x 256 = 4096 bytes
        ldy #0
        tya
@clr:   sta VID_DATA
        iny
        bne @clr
        dex
        bne @clr

        ; tiles 0..3: empty, solid mountain (2), solid hill (3), solid ground (4)
        lda #<TILES
        ldx #>TILES
        ldy #VID_INCR_1
        jsr port0
        ldx #0
@solid: lda solid_of,x
        ldy #32
@sol2:  sta VID_DATA
        dey
        bne @sol2
        inx
        cpx #4
        bne @solid
        ; tiles 4 and 5: a cloud's left and right half (pixel value 1), from its outline
        ldx #0                  ; (port 0 is at tile 4 now)
@cloud: lda cloud,x             ; 8 pixels of the outline -> 4 bytes of 2 pixels each
        jsr expand
        inx
        inx
        cpx #16
        bne @cloud
        ldx #1
@cloud2: lda cloud,x
        jsr expand
        inx
        inx
        cpx #17
        bne @cloud2
        lda #6
        sta next_tile
        lda #0
        sta next_tile+1

        ; clouds into the sky's rows
        lda #0
        sta first
        lda #0
        sta band                ; (the cloud being placed: put_map uses X)
@cl:    ldx band
        lda clouds,x            ; row, column
        sta row
        lda clouds+1,x
        sta col
        lda #4
        jsr put_map
        inc col
        lda #5
        jsr put_map
        inc band
        inc band
        lda band
        cmp #clouds_end - clouds
        bne @cl

        ; the mountains (map rows 9..18) and the hills (19..29)
        lda #0
        ldx #9
        ldy #10
        jsr make_band
        lda #1
        ldx #19
        ldy #11
        jsr make_band

        ; the text in front: white on transparent (every cell, and from now on)
        lda #$01
        ldx #$00
        ldy #VID_INCR_2
        jsr port0
        ldx #16
        ldy #0
        lda #$01
@txt:   sta VID_DATA            ; (128 x 32 cells: 4096 color bytes)
        iny
        bne @txt
        dex
        bne @txt
        lda #$01
        sta SCR_COLOR

        ; layer 0: tiles, 4 bits per pixel, 320x240, map 64 x 32 at $04000, tiles at $08000
        ldx #0
        stx pos
        stx pos+1
        stx pos+2
        stx pos+3
        stx pos+4
        stx pos+5
        stx pos+6
        stx pos+7
        stx pos+8
        stx VID_L0+LR_HSCROLL
        stx VID_L0+LR_HSCROLL+1
        stx VID_L0+LR_VSCROLL
        stx VID_L0+LR_VSCROLL+1
        lda #1                  ; 64 wide, 32 tall
        sta VID_L0+LR_MAPSIZE
        lda #>MAP / 2           ; (in units of 512 bytes)
        sta VID_L0+LR_MAPBASE
        lda #>TILES / 2
        sta VID_L0+LR_TILEBASE
        lda #SKY
        sta VID_BACKDROP
        lda #LM_TILES | LD_4BPP | LC_HSCALE | LC_VSCALE
        sta VID_L0+LR_CONFIG

        ; the interrupts
        sei
        lda CINV
        sta old_cinv
        lda CINV+1
        sta old_cinv+1
        lda #<hills_irq
        sta CINV
        lda #>hills_irq
        sta CINV+1
        jsr first_event
        lda #VI_RASTER | VI_VSYNC
        sta VID_ISR             ; (forget old requests)
        sta VID_IEN
        cli
        lda #<hello
        ldx #>hello
        jmp K_PUTS

; ---- Off: everything as it was ----------------------------------------------------
off:    sei
        lda #0
        sta VID_IEN
        lda old_cinv
        sta CINV
        lda old_cinv+1
        sta CINV+1
        cli
        lda #LM_OFF
        sta VID_L0+LR_CONFIG
        lda #0
        sta VID_BACKDROP
        lda #$20                ; the palette
        jsr pal_point
        ldx #0
@pal:   lda pal_save,x
        sta VID_DATA
        inx
        cpx #52
        bne @pal
        lda #$01                ; the text's colors: as the kernel had them
        ldx #$00
        ldy #VID_INCR_2
        jsr port0
        ldx #16
        ldy #0
        lda old_scr
        cmp #$10                ; (if they were transparent: the kernel's)
        bcs @col
        lda #SCR_COLOR_DEFAULT
@col:   sta SCR_COLOR
@txt:   sta VID_DATA
        iny
        bne @txt
        dex
        bne @txt
        lda old_speed
        sta SPEED
        rts

; ---- Making a band of the landscape -------------------------------------------------
; A = band (0 mountains, 1 hills), X = its first map row, Y = rows. For every tile
; column: the outline's height over its 8 pixels, then every tile of the column,
; pixel by pixel. A tile of one color is one of the solid tiles; any other is new.
make_band:
        sta band
        stx first
        sty rows
        lda #0
        sta col
@col:   ldx #0                  ; the heights: x = col x 8 + 0..7
@h:     txa
        sta tmp
        lda col
        asl
        asl
        asl
        ora tmp
        sta xlo
        lda col
        lsr
        lsr
        lsr
        lsr
        lsr
        sta xhi
        jsr height
        sta hbuf,x
        inx
        cpx #8
        bne @h
        lda #0
        sta row
@row:   lda row
        asl
        asl
        asl
        sta ytop
        jsr make_tile           ; -> A = the tile's number (low), X = (high)
        jsr put_map_ax
        inc row
        lda row
        cmp rows
        bne @row
        inc col
        lda col
        cmp #64
        bne @col
        rts

; The outline's height at x (xhi:xlo, 0..511), in pixels from the band's top.
;   mountains: 36 + sin(x/2)/4 + sin(3x/2)/8      hills: 22 + sin(x+96)/8 + sin(2x+30)/16
; (Each sine wraps around exactly at x = 512: the map's width, so the band joins up.)
height: lda band
        bne @hills
        lda xhi                 ; x / 2
        lsr
        lda xlo
        ror
        tay
        lda sine,y
        jsr sar2
        clc
        adc #36
        sta tmp
        lda xlo                 ; 3x / 2: (x + 2x) / 2
        asl
        sta yy
        lda xhi
        rol
        sta first_v
        lda yy
        clc
        adc xlo
        sta yy
        lda first_v
        adc xhi
        lsr
        lda yy
        ror
        tay
        lda sine,y
        jsr sar2
        jsr sar1
        jmp @sum
@hills: lda xlo
        clc
        adc #96
        tay
        lda sine,y
        jsr sar2
        jsr sar1
        clc
        adc #22
        sta tmp
        lda xlo
        asl
        clc
        adc #30
        tay
        lda sine,y
        jsr sar2
        jsr sar2
@sum:   clc
        adc tmp
        bpl @ok                 ; (above the band's top: 0)
        lda #0
@ok:    rts

sar2:   jsr sar1                ; signed divide by 4 / by 2
sar1:   cmp #$80
        ror
        rts

; The tile at (col, row) of the band: its 64 pixels into tbuf -> its number
make_tile:
        lda #$FF
        sta uni
        ldy #0                  ; tbuf index
@py:    tya                     ; y = ytop + pixel row (tbuf index / 4)
        lsr
        lsr
        clc
        adc ytop
        sta yy
        ldx #0
@px:    lda hbuf,x              ; two pixels -> one byte
        jsr color
        asl
        asl
        asl
        asl
        sta tmp
        lda hbuf+1,x
        jsr color
        ora tmp
        sta tbuf,y
        iny
        inx
        inx
        cpx #8
        bne @px
        cpy #32
        bne @py
        lda uni                 ; one color: a solid tile (0 empty, 2/3/4 -> tiles 1/2/3)
        bmi @new
        beq @zero
        cmp #5
        bcs @new
        sec
        sbc #1
@zero:  ldx #0
        rts
@new:   lda next_tile           ; a new tile: TILES + number x 32
        sta xlo
        lda next_tile+1
        sta xhi
        ldx #5
@x32:   asl xlo
        rol xhi
        dex
        bne @x32
        lda xlo
        clc
        adc #<TILES
        pha
        lda xhi
        adc #>TILES
        tax
        pla
        ldy #VID_INCR_1
        jsr port0
        ldx #0
@w:     lda tbuf,x
        sta VID_DATA
        inx
        cpx #32
        bne @w
        lda next_tile
        ldx next_tile+1
        inc next_tile
        bne @done
        inc next_tile+1
@done:  rts

; A pixel's color (pixel value 1..6, palette offset 1 -> entries 17..22) at height A, row yy
;   mountains: above the outline 0; its first 3 pixels: snow (5); below: rock (2)
;   hills: above: rock (2, the mountains going on behind: one layer, one color, so its
;   different speed doesn't show); 3 pixels of grass (6); hill (3); from 72 down: ground (4)
color:  sta first_v             ; (the outline's height here)
        lda yy
        cmp first_v
        bcc @above              ; above it
        sec
        sbc first_v
        cmp #3
        bcs @below
        lda band
        bne @grass
        lda #5
        bne @got
@grass: lda #6
        bne @got
@below: lda band
        beq @rock
        lda yy
        cmp #72
        bcc @hill
        lda #4
        bne @got
@hill:  lda #3
        bne @got
@rock:  lda #2
        bne @got
@above: lda band
        beq @c0
        lda #2                  ; (hills: the rock behind)
        bne @got
@c0:    lda #0
@got:   sta first_v             ; all one color so far? (X and Y are the caller's)
        lda uni
        cmp #$FF
        bne @cmp
        lda first_v             ; the tile's first pixel: its color for now
        sta uni
        rts
@cmp:   cmp first_v
        beq @ret
        lda #$FE                ; mixed: $FE (negative = not uniform)
        sta uni
@ret:   lda first_v
        rts

; Map entry (row, col) = tile A (low byte; X = bits 9..8), palette offset 1
put_map:
        ldx #0
put_map_ax:
        pha
        txa
        ora #$10                ; palette offset 1: pixel values 1..15 -> entries 17..31
        pha
        lda row                 ; MAP + ((first + row) x 64 + col) x 2
        clc
        adc first
        sta tmp
        lda #0
        sta xhi
        lda tmp
        ldx #7                  ; x 128
@m:     asl
        rol xhi
        dex
        bne @m
        sta xlo
        lda col
        asl
        clc
        adc xlo
        pha
        lda xhi
        adc #>MAP
        tax
        pla
        ldy #VID_INCR_1
        jsr port0
        pla
        tay
        pla
        sta VID_DATA
        sty VID_DATA
        rts

; Port 0 to video address $0XXAA (X = middle byte, A = low byte), Y = step | bit 16
port0:  sta VID_ADDR_L
        stx VID_ADDR_M
        sty VID_ADDR_H
        rts

; Port 0 to palette byte A ($1F000 + A), step 1
pal_point:
        ldx #>(VRAM_PALETTE & $FFFF)
        ldy #VID_INCR_1 | ^VRAM_PALETTE
        bne port0

; One byte of a 1-bit outline (A) -> 4 bytes of 4-bit pixels (value 1 where set)
expand: ldy #4
@e:     asl
        pha
        lda #0
        bcc @l
        lda #$10
@l:     sta tmp
        pla
        asl
        pha
        lda tmp
        bcc @r
        ora #$01
@r:     sta VID_DATA
        pla
        dey
        bne @e
        rts

; ---- The interrupt handler -------------------------------------------------------
hills_irq:
        lda VID_ISR
        and #VI_RASTER
        beq @vsync
        sta VID_ISR             ; acknowledge
        jsr next_event
@vsync: lda VID_ISR
        and #VI_VSYNC
        beq @done
        sta VID_ISR
        jsr frame
@done:  jmp (old_cinv)

; A raster event: the sky one shade lighter, maybe a new band's scroll; then the next.
next_event:
        ldx event
        cpx #NEV
        bcs @none
        lda ev_color,x
        sta VID_BACKDROP
        lda ev_band,x
        jsr set_scroll
        inc event
        ldx event
        cpx #NEV
        bcs @none
        lda ev_line,x
        sta VID_RASTER
        lda ev_hi,x
        sta VID_RASTER_HI
@none:  rts

; The picture is finished: move the bands on; back to the top band and the first event.
frame:  ldx #0
@b:     lda pos,x               ; pos += speed (8.8 fixed point, in layer pixels)
        clc
        adc speed_frac,x
        sta pos,x
        lda pos+1,x
        adc speed_px,x
        sta pos+1,x
        lda pos+2,x
        adc #0
        and #1                  ; (the map is 512 wide)
        sta pos+2,x
        inx
        inx
        inx
        cpx #9
        bne @b
first_event:
        lda #SKY
        sta VID_BACKDROP
        lda #0
        sta event
        jsr set_scroll
        lda ev_line
        sta VID_RASTER
        lda ev_hi
        sta VID_RASTER_HI
        rts

; Layer 0's HSCROLL = band A's position
set_scroll:
        sta tmp
        asl
        adc tmp                 ; x 3
        tay
        lda pos+1,y
        sta VID_L0+LR_HSCROLL
        lda pos+2,y
        sta VID_L0+LR_HSCROLL+1
        rts

; ---- Data ---------------------------------------------------------------------------
hello:  .byte "HILLS: LAYERS, SCROLLING, INTERRUPTS. RUN ", '"', "HILLS", '"', " AGAIN: OFF", CR, LF, 0

; The raster events: the line BEFORE the one where it matters (a layer draws a
; line ahead), the sky's shade from there, the band whose scroll applies.
ev_line:  .byte <31, <63, <95, <127, <143, <175, <207, <239, <271, <303
ev_hi:    .byte 0, 0, 0, 0, 0, 0, 0, 0, $80, $80
ev_color: .byte SKY+1, SKY+2, SKY+3, SKY+4, SKY+4, SKY+5, SKY+6, SKY+7, SKY+8, SKY+9
ev_band:  .byte 0, 0, 0, 0, 1, 1, 1, 1, 1, 2
; The bands' speeds per picture, in layer pixels (8.8): clouds 1/4, mountains 5/8, hills 3/2
speed_frac: .byte $40, 0, 0,  $A0, 0, 0,  $80, 0, 0      ; (indexed by band x 3, like pos)
speed_px:   .byte 0,   0, 0,  0,   0, 0,  1,   0, 0

; Our colors (palette: GGGGBBBB, 0000RRRR): 17 cloud, 18 rock, 19 hill, 20 ground,
; 21 snow, 22 grass
colors: .byte $FF, $0F,  $47, $05,  $A3, $03,  $42, $07,  $DF, $0D,  $D4, $06
; The sky, darker at the top: entries 32..41
sky:    .byte $3A, $01,  $4B, $02,  $5B, $02,  $6C, $03,  $7C, $04
        .byte $8D, $05,  $9D, $06,  $AE, $07,  $BE, $08,  $CF, $09
; The solid tiles' bytes: empty, rock, hill, ground
solid_of: .byte $00, $22, $33, $44
; A cloud, 16 x 8 pixels: (left byte, right byte) per row
cloud:  .byte %00000111, %10000000
        .byte %00011111, %11100000
        .byte %00111111, %11111000
        .byte %01111111, %11111100
        .byte %11111111, %11111110
        .byte %11111111, %11111111
        .byte %01111111, %11111110
        .byte %00011111, %11111000
; Where the clouds are: (map row, column)
clouds: .byte 2, 5,  1, 20,  4, 13,  3, 33,  1, 47,  5, 40,  2, 58,  6, 26
clouds_end:

sine:
        .byte $00, $03, $06, $09, $0C, $10, $13, $16, $19, $1C, $1F, $22, $25, $28, $2B, $2E
        .byte $31, $33, $36, $39, $3C, $3F, $41, $44, $47, $49, $4C, $4E, $51, $53, $55, $58
        .byte $5A, $5C, $5E, $60, $62, $64, $66, $68, $6A, $6B, $6D, $6F, $70, $71, $73, $74
        .byte $75, $76, $78, $79, $7A, $7A, $7B, $7C, $7D, $7D, $7E, $7E, $7E, $7F, $7F, $7F
        .byte $7F, $7F, $7F, $7F, $7E, $7E, $7E, $7D, $7D, $7C, $7B, $7A, $7A, $79, $78, $76
        .byte $75, $74, $73, $71, $70, $6F, $6D, $6B, $6A, $68, $66, $64, $62, $60, $5E, $5C
        .byte $5A, $58, $55, $53, $51, $4E, $4C, $49, $47, $44, $41, $3F, $3C, $39, $36, $33
        .byte $31, $2E, $2B, $28, $25, $22, $1F, $1C, $19, $16, $13, $10, $0C, $09, $06, $03
        .byte $00, $FD, $FA, $F7, $F4, $F0, $ED, $EA, $E7, $E4, $E1, $DE, $DB, $D8, $D5, $D2
        .byte $CF, $CD, $CA, $C7, $C4, $C1, $BF, $BC, $B9, $B7, $B4, $B2, $AF, $AD, $AB, $A8
        .byte $A6, $A4, $A2, $A0, $9E, $9C, $9A, $98, $96, $95, $93, $91, $90, $8F, $8D, $8C
        .byte $8B, $8A, $88, $87, $86, $86, $85, $84, $83, $83, $82, $82, $82, $81, $81, $81
        .byte $81, $81, $81, $81, $82, $82, $82, $83, $83, $84, $85, $86, $86, $87, $88, $8A
        .byte $8B, $8C, $8D, $8F, $90, $91, $93, $95, $96, $98, $9A, $9C, $9E, $A0, $A2, $A4
        .byte $A6, $A8, $AB, $AD, $AF, $B2, $B4, $B7, $B9, $BC, $BF, $C1, $C4, $C7, $CA, $CD
        .byte $CF, $D2, $D5, $D8, $DB, $DE, $E1, $E4, $E7, $EA, $ED, $F0, $F4, $F7, $FA, $FD

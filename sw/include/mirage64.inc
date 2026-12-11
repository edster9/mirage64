; ============================================================================
; Mirage 64 — hardware addresses (include in every 6502 program)
; ============================================================================
; Keep in sync with rtl/system_top.v and the chips in rtl/ (video, uart, sysctl, sid, timer).

.ifndef MIRAGE64_INC            ; include once, even if several files ask
MIRAGE64_INC = 1

; ---- Video chip ($D000) -----------------------------------------------------
; Its 128 KB of video memory is reached only through two ports, ADDR + DATA:
;   set VID_ADDR_L/M/H, then each read or write of VID_DATA moves ADDR on by the step.
; Port 0 is for programs. Port 1 belongs to the kernel's screen driver.
VID_ADDR_L   = $D000    ; R/W  port 0: video memory address bits 7..0
VID_ADDR_M   = $D001    ; R/W  bits 15..8
VID_ADDR_H   = $D002    ; R/W  bit 0 = bit 16; bits 7..4 = step (see VID_INCR_*)
VID_DATA     = $D003    ; R/W  the byte at ADDR (then ADDR += step)
VID_ADDR1_L  = $D004    ; R/W  port 1 (the kernel's): the same four registers
VID_ADDR1_M  = $D005
VID_ADDR1_H  = $D006
VID_DATA1    = $D007
VID_MODE     = $D008    ; R/W  bit 0 = 40 columns; bit 7 = test pattern
VID_SCROLL   = $D009    ; R/W  map row shown at the top (0..31): hardware scrolling
VID_CURSOR_X = $D00A    ; R/W  cursor column
VID_CURSOR_Y = $D00B    ; R/W  cursor row (on the screen, 0..29)
VID_CURSOR   = $D00C    ; R/W  bit 0 on, bit 1 blink, bit 2 underline
VID_MAPBASE  = $D00D    ; R/W  text map at video address MAPBASE * $2000
VID_FRAME    = $D00E    ; R    frame counter: +1 every 1/60 s
VID_LINE     = $D00F    ; R    scanline (bits 7..0)
VID_LINE_HI  = $D010    ; R    scanline bits 9..8
; Interrupts (Phase 10): the same registers as the C64's VIC-II chip
VID_RASTER_HI = $D011   ; W bit 7 = raster interrupt line bit 8;  R bit 7 = scanline bit 8
VID_RASTER   = $D012    ; W raster interrupt line (0..511, bits 7..0); R scanline bits 7..0
VID_ISR      = $D019    ; R interrupts that happened (bit 7: an enabled one is waiting);
                        ; W 1s acknowledge (clear) them
VID_IEN      = $D01A    ; R/W which of them interrupt the CPU
VID_ISRSET   = $D02F    ; W   (Day 9) 1s SET those flags of VID_ISR (a program playing the VIC-II's part)
VI_RASTER    = %00000001 ; ... the raster line is next (the line before it has just ended)
VI_VSYNC     = %00001000 ; ... the picture is finished (line 479 drawn)
; Layers (Phase 10b): layer 1 in front (the text screen at power-on), layer 0 behind;
; color 0 = transparent; where both are 0: BACKDROP.
VID_BACKDROP = $D020    ; R/W the palette entry where no layer draws
VID_L0       = $D030    ; layer 0's 8 registers (VID_L0 + LR_...)
VID_L1       = $D038    ; layer 1's
LR_CONFIG    = 0        ; bits 1..0 mode (LM_*), 3..2 bits per pixel (LD_*), LC_* flags
LR_MAPSIZE   = 1        ; bits 1..0 width, 3..2 height: 0 = 32, 1 = 64, 2 = 128, 3 = 256 tiles
LR_MAPBASE   = 2        ; the map at video address MAPBASE * 512
LR_TILEBASE  = 3        ; tiles / the bitmap at TILEBASE * 512
LR_HSCROLL   = 4        ; (2 bytes) the map pixel at the left edge (0..1023); high byte bits 7..4:
                        ;   a bitmap's palette offset
LR_VSCROLL   = 6        ; (2 bytes) the map pixel at the top (0..1023)
LM_OFF       = 0
LM_TEXT      = 1
LM_TILES     = 2
LM_BITMAP    = 3
LD_1BPP      = %0000
LD_2BPP      = %0100
LD_4BPP      = %1000
LD_8BPP      = %1100
LC_HSCALE    = %00010000 ; pixels twice as wide (320 across)
LC_VSCALE    = %00100000 ; pixels twice as tall (240 lines)
LC_TW16      = %01000000 ; tiles 16 wide (else 8)
LC_TH16      = %10000000 ; tiles 16 tall (else 8)
; Sprites (Phase 10c): 64, attributes at video address $1F800 + 8 x n (SPR_*)
VID_SPRITES  = $D021    ; R/W bit 0 = on, bit 1 = coordinates 320x240 (pixels doubled)
VID_COLLIDE  = $D01E    ; R   collision masks that met in the last picture
VI_SPRCOL    = %00000100 ; ISR/IEN: sprites collided in the picture that just ended
VRAM_SPRITES = $1F800
SPR_ADDR     = 0        ; image address bits 12..5 (image address / 32)
SPR_MODE     = 1        ; bits 3..0 image address bits 16..13; bit 7: 8 bits per pixel (else 4)
SPR_X        = 2        ; (2 bytes) 0..1023
SPR_Y        = 4        ; (2 bytes) 0..1023
SPR_FLAGS    = 6        ; bits 7..4 collision mask, 3..2 Z (SZ_*), bit 1 flip upside down, bit 0 sideways
SPR_SIZE     = 7        ; bits 7..6 height, 5..4 width (SS_*), 3..0 palette offset
SZ_OFF       = %0000
SZ_BACK      = %0100    ; behind layer 0
SZ_MIDDLE    = %1000    ; between the layers
SZ_FRONT     = %1100    ; in front of everything
SS_8         = 0
SS_16        = 1
SS_32        = 2
SS_64        = 3
; A tile map entry: byte 0 = tile number bits 7..0; byte 1 = bits 1..0 tile number bits 9..8,
; bit 2 flip sideways, bit 3 flip upside down, bits 7..4 palette offset (color = offset*16 + pixel)

VID_INCR_0   = $00      ; steps for VID_ADDR_H (bits 7..4)
VID_INCR_1   = $10
VID_INCR_2   = $20
VID_INCR_256 = $90
VID_INCR_80  = $C0
VM_40COL     = %00000001
VM_TEST      = %10000000
VC_ON        = %00000001
VC_BLINK     = %00000010
VC_UNDERLINE = %00000100

; Video memory map: text map at $00000 (cell = row*256 + col*2: char, then colors
; = background*16 + foreground), font at $1E000 (16 bytes per character),
; palette at $1F000 (2 bytes per color: GGGGBBBB, 0000RRRR).
VRAM_FONT    = $1E000
VRAM_PALETTE = $1F000
SCREEN_ROWS  = 30

; The text color the screen driver uses: background*16 + foreground (palette 0-15).
; A fixed zero-page address, so BASIC can change it: POKE 255,30 = light blue on white.
SCR_COLOR    = $FF
SCR_COLOR_DEFAULT = $6E ; light blue (14) on blue (6), like a C64

; ---- Serial port / UART ($D100) -------------------------------------------
UART_DATA   = $D100 ; R    oldest received byte (reading REMOVES it from the FIFO)
                    ; W    queue a byte to send
UART_STATUS = $D101 ; R    bit 7 RX_READY  6 TX_READY  5 TX_IDLE  4 OVERRUN  3 INTR
                    ; W    a 1 in bit 4 / bit 3 clears OVERRUN / INTR ("write 1 to clear")
UART_RX_READY = %10000000   ; a received byte is waiting   (BIT UART_STATUS -> N flag)
UART_TX_READY = %01000000   ; room to queue a byte to send (BIT UART_STATUS -> V flag)
UART_TX_IDLE  = %00100000   ; all queued bytes have been sent
UART_OVERRUN  = %00010000   ; received bytes were lost
UART_INTR     = %00001000   ; a Ctrl-C ($03) arrived (it is ALSO in the FIFO)

; ---- Keyboard controller ($D200) ------------------------------------------
; Key events (USB HID key codes). Reading never changes anything; writing
; KBD_EVENT removes the oldest event.
KBD_STATUS  = $D200 ; R    bit 7 EVENT waiting, bit 6 RESTORE (Page Up: the NMI; Day 9), bit 4 OVERRUN,
                    ;      bit 3 INTR (Ctrl+C). W: 1s clear RESTORE / OVERRUN / INTR
                    ; W    a 1 in bit 4 / 3 clears OVERRUN / INTR
KBD_CODE    = $D201 ; R    the oldest event's key code (4 = A ... 40 = Enter)
KBD_EVENT   = $D202 ; R    bit 0 = pressed (0 = released), bit 1 = typematic repeat
                    ; W    any value: remove the oldest event
KBD_MODS    = $D203 ; R    modifiers held: bit 0 L-Ctrl 1 L-Shift 2 L-Alt 3 L-GUI 4-7 the right ones
KBD_REPEAT  = $D204 ; R/W  bit 0 = typematic on (held keys repeat)
KBD_EVMODS  = $D205 ; R    the modifiers held when the oldest event happened
KBD_KEYS    = $D210 ; R    32 bytes: key N held = bit (N & 7) of KBD_KEYS + N/8
KBD_EVENT_WAITING = %10000000
KBD_INTR    = %00001000
KBD_RESTORE = %01000000
KMOD_CTRL   = %00010001 ; either Ctrl
KMOD_SHIFT  = %00100010 ; either Shift

; ---- System control registers ($D600) ------------------------------------
LEDS      = $D600   ; R/W  8 LEDs, 1 = on
SPEED     = $D601   ; R/W  CPU speed: 0=3.15 MHz 1=6.29 MHz 2=12.6 MHz 3=25.2 MHz
SWITCHES  = $D602   ; R    board switches in bits 2..0
MACHINE_ID = $D603  ; R    always $64 on a Mirage 64
BANK      = $D604   ; R/W  bit 0 = BASIC ROM off (RAM at $A000), bit 1 = kernel ROM off (RAM at $E000),
                    ;      bit 7 = NTSC C64 clock (sound chip, timer). Like the C64's $01. (Phase 9)
                    ;      bit 6 = the 6510 port (Day 9): writes to $0001 set bits 1-0 as the C64's
                    ;      $01 does (bit 0 LORAM, bit 1 HIRAM: kernel ROM if HIRAM, BASIC if both)
RAMBANK   = $D605   ; R/W  which 8 KB of banked RAM the window $A000-$BFFF shows: 0 = the ordinary
                    ;      RAM there, 1..255 = banked RAM (2 MB). Reads see it with BASIC off
                    ;      (BANK bit 0); writes always go to it. (Phase 11)
BUILD     = $D606   ; R    what built it: 0 = the simulator, 2 = the board (Gowin; 1 = open-source tools, retired)
CLOCK     = $D607   ; R    the master clock in 100 kHz: 252 = 25.2 MHz (simulator), 250 = 25.0 MHz (board)
BANK_WINDOW = $A000 ; the banked RAM's window (8 KB)
BANK_BASIC_OFF = %00000001
BANK_KERNAL_OFF = %00000010
BANK_NTSC = %10000000

; ---- Sound chip ($D400): SID-compatible (Phase 9) ---------------------------------
; The Commodore 64's SID registers. Voice 2 = voice 1 + 7, voice 3 = + 14.
SID         = $D400
SID_FREQ_LO = $D400 ; voice 1: frequency (note = FREQ x 985248 / 16777216 Hz)
SID_FREQ_HI = $D401
SID_PW_LO   = $D402 ; voice 1: pulse width (12 bits)
SID_PW_HI   = $D403
SID_CTRL    = $D404 ; voice 1: noise pulse saw tri | test ring sync GATE
SID_AD      = $D405 ; voice 1: attack | decay
SID_SR      = $D406 ; voice 1: sustain | release
SID_FC_LO   = $D415 ; filter cutoff, bits 2..0
SID_FC_HI   = $D416 ; filter cutoff, bits 10..3
SID_RES_FILT = $D417 ; resonance | filter ext v3 v2 v1
SID_MODE_VOL = $D418 ; 3OFF HP BP LP | volume
SID_OSC3    = $D41B ; R  voice 3's waveform (top 8 bits): random numbers with noise
SID_ENV3    = $D41C ; R  voice 3's envelope level
SID_MODEL   = $D41D ; Mirage 64 only: bit 0 = 8580 model (0 = 6581)

; ---- Math unit ($D300): multiply, divide (Phase 16) ------------------------------
; Write A (and AH for a divide), MODE, then B: writing MATH_B_HI starts it; read the
; RESULT (the CPU waits the few clocks until it's ready, 17 at most).
MATH_A_LO  = $D300  ; R/W  multiplicand / dividend bits 15..0
MATH_A_HI  = $D301
MATH_B_LO  = $D302  ; R/W  multiplier / divisor
MATH_B_HI  = $D303  ; R/W  (writing it STARTS the operation)
MATH_AH_LO = $D304  ; R/W  dividend bits 31..16 (divide)
MATH_AH_HI = $D305
MATH_MODE  = $D306  ; R/W  bit 0: 0 multiply, 1 divide; bit 1: signed; bit 2: accumulate
                    ;      (RESULT += each product). Writing MODE clears RESULT.
MATH_R0    = $D308  ; R    multiply: product bits 7..0 (R1 15..8, R2 23..16, R3 31..24)
MATH_R1    = $D309  ;      divide: R0/R1 the quotient, R2/R3 the remainder
MATH_R2    = $D30A
MATH_R3    = $D30B
MATH_STATUS = $D30C ; R    bit 0 busy, bit 7 the last divide failed (by zero / too big)
MATH_MUL   = %00
MATH_DIV   = %01
MATH_SIGNED = %10
MATH_ACC   = %100

; ---- Gamepads ($D700): two PS2 pads, asked ~90 times a second (Phase 10d) -------
PAD1      = $D700   ; R    pad 1, 1 = pressed: bit 0 SELECT 1 L3 2 R3 3 START 4 UP 5 RIGHT 6 DOWN 7 LEFT
PAD1H     = $D701   ; R    bit 0 L2 1 R2 2 L1 3 R1 4 TRIANGLE 5 CIRCLE 6 CROSS 7 SQUARE
PAD2      = $D702   ; R    pad 2, the same
PAD2H     = $D703
PAD_STATUS = $D704  ; R    bit 0: pad 1 answers (is connected), bit 1: pad 2
PAD_ID1   = $D705   ; R    $41 digital pad, $73 analog (0: none)
PAD_ID2   = $D706
PAD1_RX   = $D708   ; R    (Day 9) pad 1's sticks: right X, right Y, left X, left Y: 0..255,
PAD1_RY   = $D709   ;      128 = the middle, up / left = 0 (128 when the pad is digital).
PAD1_LX   = $D70A   ;      The chip switches DualShock pads to analog mode by itself.
PAD1_LY   = $D70B
PAD2_RX   = $D70C   ;      pad 2's: the same
PAD2_RY   = $D70D
PAD2_LX   = $D70E
PAD2_LY   = $D70F

; ---- Blitter ($D800): draws into video memory by itself (Phase 17) --------------------
; A job: HEIGHT rows of WIDTH bytes. Each byte: video[d] = FILL: VALUE / COPY: RAM[s >> 8];
; then d += DSTEP, s += SSTEP; each new row starts at the last row's start + DROW / SROW.
; Registers keep their values; GO starts a job (the CPU waits if one is still running).
BLT_DST    = $D800  ; (3) destination: video address (bit 16 in bit 0 of the third byte)
BLT_DSTEP  = $D803  ; (2) signed: added after each byte (1: across, 160/320: down a column)
BLT_DROW   = $D805  ; (2) signed: added to the row's start for the next row
BLT_SRC    = $D807  ; (3) source x 256: fraction, then the main RAM address (lo, hi)
BLT_SSTEP  = $D80A  ; (3) signed 16.8: fraction, lo, hi ($000100 = 1 byte; $000080 = half)
BLT_SROW   = $D80D  ; (3) signed 16.8: added to the row's start for the next row
BLT_WIDTH  = $D810  ; (2) bytes a row (0 = no job)
BLT_HEIGHT = $D812  ; (2) rows (0 = no job)
BLT_VALUE  = $D814  ; FILL: the byte; COPY + TRANS: the byte NOT copied (transparent)
BLT_MODE   = $D815  ; bit 0 COPY (else FILL), bit 1 TRANS
BLT_GO     = $D816  ; W: start the job
BLT_STATUS = $D816  ; R: bit 7 busy, bit 6 a GO is waiting
BLT_ERR    = $D817  ; (2) LINE: the error at the start (signed; usually the big extent / 2)
BLT_EMIN   = $D819  ; (2) LINE: taken from the error each pixel (the small extent)
BLT_EMAJ   = $D81B  ; (2) LINE: added back when it goes below 0 (the big extent): a step DROW
BM_FILL    = %00000000
BM_COPY    = %00000001
BM_TRANS   = %00000010
BM_RECT    = %00000000  ; (bits 3-2: what kind of job)
BM_LINE    = %00000100  ; WIDTH pixels of VALUE from DST: DSTEP along, DROW sideways (Bresenham)
BM_SPANS   = %00001000  ; HEIGHT rows from DST (x = 0), DROW apart: VALUE from left to right;
                        ;   the ends: 4 tables in RAM from SRC's address, a page apart (left lo,
                        ;   left hi, right lo, right hi), one entry a row
BM_SRCV    = %00010000  ; COPY: the source is video memory (bit 16 of its address: BLT_SRCB)
BM_TRANS4  = %00100000  ; COPY: a 4-bit source pixel equal to VALUE's low 4 bits is see-through
BM_SWAP4   = %01000000  ; COPY: the two 4-bit pixels of each source byte change places (mirroring)
BLT_SRCB   = $D81D      ; bit 0: bit 16 of the source address (BM_SRCV)
BLT_SRFRAC = $D81E      ; RECT: a fraction of a source row added up each destination row (/256) ...
BLT_SRSTRIDE = $D81F    ; ... past a whole row: the source moves this many more bytes (the row length)

; ---- Timer ($DC00): the C64 CIA's timer A (Phase 9) ---------------------------------
TIMER_LO  = $DC04   ; W latch / R counter, low byte  (counts the C64 clock: 985,248 Hz)
TIMER_HI  = $DC05   ; W latch / R counter, high byte
TIMER_ICR = $DC0D   ; R bit 0 = ran out (reading clears it), bit 7 = it requests an interrupt;
                    ; W bit 7 = 1 set / 0 clear the mask bits given (bit 0: interrupt when it runs out)
TIMER_CRA = $DC0E   ; bit 0 START, bit 3 ONE-SHOT, bit 4 LOAD (copy the latch into the counter)
TIMER_BLO = $DC06   ; (Day 9) timer B: latch / counter, low byte
TIMER_BHI = $DC07   ;                  high byte
TIMER_CRB = $DC0F   ; bit 0 START, 3 ONE-SHOT, 4 LOAD; bits 6-5: 00 count the C64 clock, 10 count A's run-outs
                    ; (ICR bit 1 = timer B ran out)
; Timer 2 (Day 9): the same chip again at $DD00, on the CPU's NMI (as the C64's CIA 2)
CIA2_ALO  = $DD04
CIA2_AHI  = $DD05
CIA2_BLO  = $DD06
CIA2_BHI  = $DD07
CIA2_ICR  = $DD0D
CIA2_CRA  = $DD0E
CIA2_CRB  = $DD0F

; ---- SPI controller: the SD card ($D500) ----------------------------------
SPI_DATA   = $D500  ; R/W  write: send a byte (and receive one); read: the byte received
SPI_CTRL   = $D501  ; W    bit 0 = select the card (CS), bit 1 = slow clock (~393 kHz)
SPI_STATUS = $D501  ; R    bit 7 = busy, bit 6 = no card in the socket, bits 1..0 as written
SPI_CS     = %00000001
SPI_SLOW   = %00000010
SPI_BUSY   = %10000000
SPI_NOCARD = %01000000

; ---- Kernel entry points (a jump table in ROM; these addresses never move) --
; Call them with JSR from any program, e.g. typed in with the monitor.
; New entries are added BELOW the old ones (the table grows downward from $FFF2).
K_RDLINE  = $FFDD   ; read a line with echo and editing: A/X = buffer, Y = max length
                    ;   -> X = length, C = 1 if Escape cancelled it          (Y lost)
K_CHRIN   = $FFE0   ; wait for a byte from the serial port -> A          (X, Y kept)
K_CHROUT  = $FFE3   ; send the byte in A                                (A, X, Y kept)
K_CHKIN   = $FFE6   ; byte waiting? C=1 and A = byte; else C=0 (no wait) (X, Y kept)
K_CRLF    = $FFE9   ; start a new line (sends CR, LF)                   (X, Y kept)
K_PRBYTE  = $FFEC   ; print A as two hex digits                         (X, Y kept)
K_PUTS    = $FFEF   ; print the 0-terminated string at A (low) X (high)  (Y kept)
K_MONITOR = $FFF2   ; enter the monitor (never returns). From BASIC: SYS 65522

; ---- The DOS: files on the SD card (FAT32) --------------------------------
; Paths: "NAME.EXT", "GAMES/PACMAN.PRG", "/" (the root), ".." (up one).
; Names are 8.3 (up to 8 characters, a dot, up to 3), upper or lower case.
; Every call: C = 0 = done; C = 1 = failed, A = error code (K_ERRMSG names it).
K_OPEN    = $FFDA   ; open a file: A/X = path (0-terminated), Y = 0 read / 1 write
                    ;   (write: creates the file, or empties it if it exists). One file at a time.
K_CLOSE   = $FFD7   ; close it (a written file is complete only after this)
K_READ    = $FFD4   ; read a byte -> A; C = 1 at the end of the file      (X, Y kept)
K_WRITE   = $FFD1   ; write the byte in A                                  (X, Y kept)
K_LOAD    = $FFCE   ; load a whole file: A/X = path, Y = how:
                    ;   0 = a .PRG to the address in its first 2 bytes
                    ;   1 = a .PRG, but to DOS_ADDR (its address bytes are skipped)
                    ;   2 = any file, raw, to DOS_ADDR
                    ;   -> DOS_ADDR = where it went, DOS_END = the byte after it
K_SAVE    = $FFCB   ; save DOS_ADDR..DOS_END-1 as a .PRG (2-byte address + bytes): A/X = path
K_DIROPEN = $FFC8   ; start listing a directory: A/X = path ("" = the current one)
K_DIRNEXT = $FFC5   ; the next entry -> DOS_NAME, DOS_SIZE, DOS_ATTR (bit 4 = directory);
                    ;   C = 1 at the end: A = 0 and DOS_SIZE = the free space in KB (or A = an error code)
K_CHDIR   = $FFC2   ; change the current directory: A/X = path
K_MKDIR   = $FFBF   ; make a directory: A/X = path
K_DELETE  = $FFBC   ; delete a file or an empty directory: A/X = path
K_RENAME  = $FFB9   ; rename: A/X = path, DOS_ARG = pointer to the new name (same directory)
K_ERRMSG  = $FFB6   ; A = error code -> A/X = its message (0-terminated)
K_VLOAD   = $FFB3   ; load a file into VIDEO memory: A/X = path, DOS_ADDR (3 bytes) = video address
; (Phase 10)
IRQ_RETURN = $FFB0  ; JMP here to end an interrupt handler: pulls Y, X, A, then RTI

; DOS error codes
ERR_NOCARD   = 1    ; no card in the socket
ERR_CARD     = 2    ; the card didn't answer properly
ERR_NOTFAT   = 3    ; not a FAT32 card
ERR_NOTFOUND = 4    ; file or directory not found
ERR_FULL     = 5    ; the card (or the directory) is full
ERR_EXISTS   = 6    ; that name is already taken
ERR_NAME     = 7    ; not a valid 8.3 name
ERR_ISDIR    = 8    ; it's a directory (or: it's not one)
ERR_NOTEMPTY = 9    ; the directory isn't empty
ERR_NOTOPEN  = 10   ; no file open (for reading/writing)
ERR_NOROOM   = 11   ; it doesn't fit in memory there

; ---- BASIC extensions (Phase 16): four RAM vectors (see sw/basic/mirage_extra.s) ----
; An extension (the graphics BASIC) points them at its own routines; BASIC's cold
; start puts the defaults back. Between the kernel's variables and ZP_SAVE.
XVEC_TOKEN = $02D8  ; typing a line: is this word one of yours?
XVEC_LIST  = $02DA  ; LIST: print your keyword
XVEC_STMT  = $02DC  ; run your statement
XVEC_FUNC  = $02DE  ; your function in an expression

; ---- BASIC ROM entry points ($A000) -------------------------------------
BASIC_COLD = $A000  ; start BASIC fresh (erases the program)
BASIC_WARM = $A003  ; back to BASIC's READY. (keeps the program). Monitor: A003R

; ---- Character codes ------------------------------------------------------
.ifndef CR          ; (Microsoft BASIC defines CR and LF itself)
CR  = $0D           ; carriage return: Enter key / start of line
.endif
.ifndef LF
LF  = $0A           ; line feed: next line
.endif
BEL = $07           ; bell
BS  = $08           ; backspace
FF  = $0C           ; form feed: clear the screen
ESC = $1B           ; escape
DEL = $7F           ; delete (what many terminals send for Backspace)
CTRL_C = $03        ; "stop!"
; Cursor movement (from the keyboard's arrow keys; PRINT them to move the cursor)
CH_HOME  = $13      ; cursor to the top left (Shift+Home = FF: clear screen)
CH_LEFT  = $1C
CH_RIGHT = $1D
CH_UP    = $1E
CH_DOWN  = $1F

; ---- Memory map -------------------------------------------------------------
; $0000-$00DF  zero page: BASIC's variables (free for programs when BASIC isn't used)
; $00E0-$00FE  zero page: kernel and monitor        $00FF  SCR_COLOR (text color)
; $0100-$01FF  stack
; $0200-$02DF  kernel variables (monitor input line = LINK_BUF, the screen's line links)
; $02E0-$02FF  ZP_SAVE: for programs that need all of zero page (SIDPLAY)
; $0300-$0313  free for machine code (SIDPLAY's variables)
; $0314-$0319  the interrupt vectors (CINV, CBINV, NMINV), as on the C64; $031A-$031B RESTOREV
; $0320-$03FF  free for machine code (call it with SYS) (SIDPLAY: $0320-$07FF)
; $0400-$9AFF  BASIC program and variables
; $9B00-$9BFF  the DOS's variables
; $9C00-$9DFF  the DOS's block buffer (files, directories)
; $9E00-$9FFF  the DOS's FAT buffer
; $A000-$BFFF  BASIC ROM (writes go to the RAM underneath: RAMBANK 0 = main RAM, 1..255 banked RAM)
; $C000-$CFFF  RAM (video memory is NOT here: it's inside the video chip, via VID_DATA)
; $D000-$DFFF  I/O: video $D000, UART $D100, keyboard $D200, sound $D400, SPI $D500,
;              sysctl $D600, timer $DC00
; $E000-$FFFF  kernel ROM, with BASIC's start-up code (writes go to the RAM underneath)


; ---- Interrupts (Phase 10) ------------------------------------------------------
; The 6502 jumps through $FFFE on an interrupt (IRQ) and on a BRK instruction. The
; kernel saves A, X, Y on the stack (A first), then jumps through one of these RAM
; vectors, at the C64's addresses. Your handler acknowledges its chip, then returns
; with JMP IRQ_RETURN (it pulls Y, X, A and does RTI), like the C64's JMP $EA81.
CINV      = $0314   ; IRQ: the interrupt handler (power-on: acknowledge every chip, return)
CBINV     = $0316   ; BRK: the BRK instruction's handler (power-on: the same)
NMINV     = $0318   ; NMI (Day 9): the NMI handler (power-on: acknowledge timer 2, return)
RESTOREV  = $031A   ; RESTORE (Page Up, Day 9): where the kernel goes, stack reset, ROMs on
                    ;   (power-on: sound and interrupts off, then BASIC's READY. with the program kept)
ZP_SAVE   = $02E0   ; 32 bytes: a program that uses all of zero page may park $E0-$FF here

; ---- The DOS's memory ($9B00-$9FFF: BASIC's RAM ends at $9B00) ------------------
DOS_RAM   = $9B00
DOS_BUF   = $9C00   ; 512 bytes: the block being read or written
FAT_BUF   = $9E00   ; 512 bytes: a block of the FAT
DOS_ADDR  = $9BE0   ; 3 bytes: K_LOAD / K_SAVE / K_VLOAD address
DOS_END   = $9BE3   ; 2 bytes: K_LOAD / K_SAVE end (the byte after the last)
DOS_ARG   = $9BE5   ; 2 bytes: K_RENAME's new name
DOS_SIZE  = $9BE7   ; 4 bytes: K_DIRNEXT: the entry's size (bytes)
DOS_ATTR  = $9BEB   ; 1 byte:  K_DIRNEXT: attributes (bit 4 = directory)
DOS_NAME  = $9BEC   ; 13 bytes: K_DIRNEXT: "NAME.EXT", 0-terminated
RL_SOURCE = $9BF9   ; bit 7 = the line K_RDLINE just returned came from a file (LOAD "X.BAS")
DOS_MODE  = $9BFA   ; 0 = no file open, 1 = one open for reading, 2 = for writing

; ---- Mirage Link (Phase 8b): the PC talks to the kernel over serial ----------
; A packet starts with SOH; see sw/rom/link.s. A BREAK on the line resets the board.
SOH       = $01
DLE       = $10     ; Mirage Link byte stuffing: DLE, x = the byte x XOR $20 (for $03 and $10)
LINK_BUF  = $0200   ; 128 bytes the PC may use for paths and typed lines (the monitor's
                    ;   input line: free whenever the kernel waits for input)
RL_MODE   = $9BFC   ; bit 7 = K_RDLINE keeps a-z as typed (else A-Z, as BASIC wants). Power-on: 0
LINK_TYPE = $9BFB   ; bit 7 = K_CHKIN "types" LINK_BUF (a line ending in CR) before
                    ;   the keyboard; bits 6..0 = how far. POKE 39931,128 types it.

.endif ; MIRAGE64_INC

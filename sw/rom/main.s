; ============================================================================
; Mirage 64 — kernel ROM: reset, jump table, vectors (sw/rom/main.s)
; ============================================================================
; The kernel is built from several source files, linked together by ld65
; (together with BASIC, see sw/mirage64.cfg):
;   main.s     this file: what happens at power-on, and the fixed entry points
;   console.s  chrin/chkin/chrout: keyboard or serial in, screen and serial out
;   serial.s   the serial port driver, and printing helpers (crlf, prbyte, puts)
;   keyboard.s the keyboard driver (key events -> characters)
;   screen.s   the screen driver (the video chip's text screen)
;   rdline.s   the line editor = a C64-style screen editor (monitor and BASIC)
;   dos.s/sd.s the DOS (FAT32 on the SD card) and the SD card driver
;   link.s     Mirage Link: the PC reads/writes memory and calls routines over serial
;   monitor.s  the machine-language monitor
;
; How the 6502 starts: on reset it reads the 16-bit address stored at
; $FFFC/$FFFD (the "reset vector", see the CPUVECTORS segment at the bottom)
; and starts executing there.
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import chrin, chrout, chkin, crlf, prbyte, puts, rdline
.import monitor_cold, scr_init
.import dos_boot, k_open, k_close, k_read, k_write, k_load, k_save, k_diropen, k_dirnext
.import k_chdir, k_mkdir, k_delete, k_rename, k_errmsg, k_vload

.segment "KERNEL"

reset:
        sei                     ; no interrupts until the vectors are set
        cld                     ; binary arithmetic, not decimal (BCD)
        ldx #$FF
        txs                     ; stack pointer = $01FF (top of the stack page)
        lda #0
        sta LEDS                ; all LEDs off
        sta LINK_TYPE           ; nothing "typed" by the PC
        sta RL_MODE             ; K_RDLINE: capitals, as BASIC likes
        lda #UART_OVERRUN | UART_INTR
        sta UART_STATUS         ; clear the UART's OVERRUN and INTR flags
        lda #<irq_default       ; the interrupt vectors: no handlers yet
        sta CINV
        sta CBINV
        lda #>irq_default
        sta CINV+1
        sta CBINV+1
        cli                     ; interrupts on (every chip's are off after a reset)
        jsr scr_init            ; blue screen, cursor home
        ; The link window (Phase 8b): `m64` resets the Mirage 64 with a BREAK
        ; and talks to it at once. If anything arrives over serial in the first
        ; ~60 ms, skip the autostart: a BOOT.PRG that hangs can't lock the PC
        ; out. (The bytes stay in the UART's FIFO for the prompt to serve.)
        ldy #64                 ; 64 x 256 x 11 cycles = 180,000 cycles: ~60 ms at 3.15 MHz
        ldx #0
@window:
        bit UART_STATUS         ; N = a byte is waiting
        bmi @basic
        dex
        bne @window
        dey
        bne @window
        jsr dos_boot            ; a BOOT.PRG / BOOT.BAS on the SD card? (then it runs at the prompt)
@basic: jmp BASIC_COLD          ; like a C64: power on straight into BASIC

; ----------------------------------------------------------------------------
; Interrupts (Phase 10)
; ----------------------------------------------------------------------------
; When a chip requests an interrupt (and the I flag is clear), the 6502 finishes
; its instruction, pushes the return address and the flags (P) on the stack, sets
; I (no interrupt inside the interrupt) and jumps through $FFFE. A BRK
; instruction does the same, with the B bit set in the pushed P: that's how the
; two are told apart. (Exactly the C64 kernel's entry at $FF48.)
irq:    pha                     ; save A, X, Y: the interrupted program needs them back
        txa
        pha
        tya
        pha
        tsx
        lda $0104,x             ; the pushed P (under Y, X, A)
        and #$10                ; B = a BRK instruction
        bne @brk
        jmp (CINV)              ; the interrupt handler (yours, or irq_default)
@brk:   jmp (CBINV)

; The power-on handler: nobody is listening, so acknowledge every chip. Without
; this, an interrupt switched on with no handler (POKE 53274,1) would hang the
; machine: the request stays, and the CPU is interrupted again the moment it
; returns. (The C64 kernel's acknowledges only its timer, at $EA7E.)
irq_default:
        lda TIMER_ICR           ; the timer: reading acknowledges
        lda #$FF
        sta VID_ISR             ; the video chip: writing 1s does
irq_return:                     ; the end of every handler (JMP IRQ_RETURN): the C64's $EA81
        pla
        tay
        pla
        tax
        pla
nmi:    rti                     ; (NMI: not connected)

; ----------------------------------------------------------------------------
; The jump table: fixed addresses for the kernel's routines.
; ----------------------------------------------------------------------------
; Whenever we edit the ROM, routines like chrout move to new addresses. A
; program you typed in with the monitor ("JSR $E0A3") would then jump into the
; middle of something else. So every public routine gets a JMP at an address
; that never changes; programs call THAT. (The C64 does the same: its famous
; CHROUT is "JSR $FFD2" on every model.)
; The .assert lines make the build fail if this table and mirage64.inc ever disagree.
; New entries go BELOW the old ones, so no existing address ever changes.
.segment "JUMPTABLE"
; (Phase 10)
.assert * = IRQ_RETURN, error, "jump table out of sync with mirage64.inc"
        jmp irq_return
; (the DOS's entries, Phase 8: the table grows downward)
.assert * = K_VLOAD,   error, "jump table out of sync with mirage64.inc"
        jmp k_vload
.assert * = K_ERRMSG,  error, "jump table out of sync with mirage64.inc"
        jmp k_errmsg
.assert * = K_RENAME,  error, "jump table out of sync with mirage64.inc"
        jmp k_rename
.assert * = K_DELETE,  error, "jump table out of sync with mirage64.inc"
        jmp k_delete
.assert * = K_MKDIR,   error, "jump table out of sync with mirage64.inc"
        jmp k_mkdir
.assert * = K_CHDIR,   error, "jump table out of sync with mirage64.inc"
        jmp k_chdir
.assert * = K_DIRNEXT, error, "jump table out of sync with mirage64.inc"
        jmp k_dirnext
.assert * = K_DIROPEN, error, "jump table out of sync with mirage64.inc"
        jmp k_diropen
.assert * = K_SAVE,    error, "jump table out of sync with mirage64.inc"
        jmp k_save
.assert * = K_LOAD,    error, "jump table out of sync with mirage64.inc"
        jmp k_load
.assert * = K_WRITE,   error, "jump table out of sync with mirage64.inc"
        jmp k_write
.assert * = K_READ,    error, "jump table out of sync with mirage64.inc"
        jmp k_read
.assert * = K_CLOSE,   error, "jump table out of sync with mirage64.inc"
        jmp k_close
.assert * = K_OPEN,    error, "jump table out of sync with mirage64.inc"
        jmp k_open
.assert * = K_RDLINE,  error, "jump table out of sync with mirage64.inc"
        jmp rdline
.assert * = K_CHRIN,   error, "jump table out of sync with mirage64.inc"
        jmp chrin
.assert * = K_CHROUT,  error, "jump table out of sync with mirage64.inc"
        jmp chrout
.assert * = K_CHKIN,   error, "jump table out of sync with mirage64.inc"
        jmp chkin
.assert * = K_CRLF,    error, "jump table out of sync with mirage64.inc"
        jmp crlf
.assert * = K_PRBYTE,  error, "jump table out of sync with mirage64.inc"
        jmp prbyte
.assert * = K_PUTS,    error, "jump table out of sync with mirage64.inc"
        jmp puts
.assert * = K_MONITOR, error, "jump table out of sync with mirage64.inc"
        jmp monitor_cold

; The 6502's three vectors live in the last 6 bytes of memory:
;   $FFFA NMI, $FFFC RESET, $FFFE IRQ/BRK
.segment "CPUVECTORS"   ; ("VECTORS" is taken: BASIC uses it for its function table)
        .word nmi
        .word reset
        .word irq

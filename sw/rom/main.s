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

.segment "KERNEL"

reset:
        sei                     ; no interrupts (we have none yet anyway)
        cld                     ; binary arithmetic, not decimal (BCD)
        ldx #$FF
        txs                     ; stack pointer = $01FF (top of the stack page)
        lda #0
        sta LEDS                ; all LEDs off
        lda #UART_OVERRUN | UART_INTR
        sta UART_STATUS         ; clear the UART's OVERRUN and INTR flags
        jsr scr_init            ; blue screen, cursor home
        jmp BASIC_COLD          ; like a C64: power on straight into BASIC

nmi:
irq:    rti                     ; not used yet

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

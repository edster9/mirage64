; ============================================================================
; Mirage 64 BASIC — configuration (sw/basic/defines_mirage.s)
; ============================================================================
; mist64/msbasic builds ten historical versions of Microsoft BASIC from one
; source tree; each machine has a "defines" file like this one choosing the
; features and the memory layout. Ours started from the W65C816SXB file (the
; newest port, also a serial-console machine).
; ============================================================================

MIRAGE := 1

; ---- Which Microsoft code base -----------------------------------------------
; CONFIG_2C = the newest one in the tree (MicroTAN, 1980): it includes all of
; Microsoft's bug fixes up to then. We do NOT define CONFIG_SMALL, so we get
; 9-digit floating point (like the C64 and Apple II), full error messages
; ("?SYNTAX ERROR", not "?SN ERROR") and the GET statement.
CONFIG_2C           := 1
CONFIG_SCRTCH_ORDER := 2
; CONFIG_NULL: the NULL statement (padding characters for slow teletypes). We
; need it for a side effect: its routine is where BASIC resets its column
; counter POSX to 0 after each line end. Without it (as in the W65C816SXB port
; we started from) POSX only grows, and TAB() stops working.
CONFIG_NULL         := 1
NULL_MAX            := $0A    ; NULL n allows n = 0..9 (as in OSI BASIC)

; ---- Zero page ----------------------------------------------------------------
; BASIC's variables live in four groups starting at these addresses. They end
; below $E0: $E0-$FF belongs to our kernel. (The input line buffer is in zero
; page too, right after LINNUM.)
ZP_START1 := $00
ZP_START2 := $0D
ZP_START3 := $5B
ZP_START4 := $66            ; NOT $65 as in the W65C816SXB port: with 9-digit floats
                            ; the group at ZP_START3 is 11 bytes ($5B-$65), and $65
                            ; would put TEMPPT on top of Z14 (that made FRE() hang).
                            ; mirage_extra.s checks this at build time.

USR             := $000A    ; the USR() function's jump vector (JMP + address)

; ---- Constants -----------------------------------------------------------------
STACK_TOP       := $FC
SPACE_FOR_GOSUB := $33
WIDTH           := 80       ; terminal width: BASIC starts a new line at column 80
WIDTH2          := 56       ; last PRINT "," zone start (zones are 14 columns wide)

; ---- Memory --------------------------------------------------------------------
; BASIC programs start at $0400. At power-on, BASIC measures how much RAM there
; is by writing and reading back each byte upward from here; it stops at $A000,
; where its own ROM answers instead of RAM. ($0300-$03FF stays free for
; machine code called with SYS; $0200-$02FF belongs to the kernel.)
RAMSTART2       := $0400

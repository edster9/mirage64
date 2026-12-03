; ============================================================================
; Mirage 64 BASIC (sw/basic/basic.s) — the file the build assembles
; ============================================================================
; Microsoft BASIC for 6502, from mist64/msbasic (a reconstruction of the
; original sources; Microsoft released its own 6502 BASIC source under the MIT
; license in 2025). The build copies third_party/msbasic, applies
; sw/basic/mirage.patch, and assembles this file with that copy first on the
; include path:
;
;   our configuration  ->  Microsoft's source (patched)  ->  our glue code
;   defines_mirage.s       msbasic.s and its 30 files        mirage_extra.s
;                                                            mirage_iscntc.s
; ============================================================================

.include "defines_mirage.s"
.include "msbasic.s"

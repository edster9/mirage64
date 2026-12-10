; ============================================================================
; Mirage 64 — the DOS: FAT32 files on the SD card (sw/rom/dos.s)
; ============================================================================
; The kernel's file system: the same FAT32 every PC reads, so a card moves
; freely between the Mirage 64 and a PC (or the lab bench's SD card panel).
;
; FAT32 in brief:
;   - The card is cut into CLUSTERS of `spc` 512-byte blocks.
;   - The FAT has a 32-bit entry per cluster: 0 = free, otherwise the NEXT
;     cluster of the same file, or >= $0FFFFFF8 = the last one. A file is a
;     chain of clusters, followed through the FAT.
;   - A directory is a file of 32-byte entries: an 8.3 name, attributes, the
;     first cluster, the size in bytes. The root directory's first cluster is
;     in the boot block; every other directory starts with "." and "..".
;   - The FSInfo block remembers the number of free clusters and where to look
;     for the next one, so nobody has to count them.
;
; Two 512-byte buffers: DOS_BUF for data and directory blocks, FAT_BUF for one
; block of the FAT (written back to both FAT copies when it changes).
;
; Errors: any routine can give up by jumping to dos_fail with A = the error
; code; that unwinds the stack to the public entry point (which saved the
; stack pointer in dos_sp) and returns C = 1, A = code to the caller.
;
; The card is mounted again at the start of every operation (3 block reads),
; so swapping cards, or the PC changing the card image, is always safe.
; ============================================================================

.setcpu "6502"
.include "mirage64.inc"

.import sd_init, sd_read, sd_write
.importzp dptr
.export blk
.export dos_fail, dos_boot, dos_getline, dos_putc, dos_out_close
.export k_open, k_close, k_read, k_write, k_load, k_save, k_diropen, k_dirnext
.export k_chdir, k_mkdir, k_delete, k_rename, k_errmsg, k_vload
.export redir_in, redir_out, run_after, boot_pending, path, out_bol

.segment "KZP": zeropage
fptr:   .res 2                  ; into FAT_BUF / scratch pointer

.segment "DOSBSS"
dv:                             ; (32-bit helpers address variables as dv + offset)
blk:    .res 4                  ; the block to read/write (sd.s)
part:   .res 4                  ; first block of the FAT32 partition
fat:    .res 4                  ; first block of the (first) FAT
data:   .res 4                  ; first block of cluster 2
fatsz:  .res 4                  ; blocks per FAT
root:   .res 4                  ; the root directory's first cluster
fsinfo: .res 4                  ; the FSInfo block
free:   .res 4                  ; free clusters ($FFFFFFFF = unknown)
next:   .res 4                  ; where to look for a free cluster
cwd:    .res 4                  ; the current directory's first cluster
serial: .res 4                  ; volume serial number (a new card: back to the root)
maxc:   .res 4                  ; highest cluster number + 1
b_lba:  .res 4                  ; which block DOS_BUF holds ($FFFFFFFF = none)
f_lba:  .res 4                  ; which block FAT_BUF holds
clus:   .res 4                  ; the directory a path leads to
fe:     .res 4                  ; FAT entry number ...
fv:     .res 4                  ; ... and its value
prev:   .res 4                  ; allocation: link the new cluster after this one (0: none)
t0:     .res 4
t1:     .res 4
fa_t:   .res 4                  ; fat_entry's own scratch (its callers keep things in t0)
dw_clus: .res 4                 ; directory walk: cluster ...
fl_first: .res 4                ; the open file: first cluster
fl_clus: .res 4                 ; current cluster
fl_pos: .res 4                  ; bytes read/written so far
fl_size: .res 4                 ; size (reading)
fl_blk: .res 4                  ; the block being read
fl_dlba: .res 4                 ; its directory entry: block ...
sv_lba: .res 4                  ; a remembered directory entry: block ...
ld_ptr: .res 2                  ; K_LOAD / K_SAVE: where the next byte goes / comes from
spc:    .res 1                  ; blocks per cluster
shift:  .res 1                  ; log2(spc)
nfats:  .res 1
f_dirty: .res 1                 ; FAT_BUF changed: write it back
dw_sec: .res 1                  ; ... block in the cluster ...
dw_idx: .res 1                  ; ... entry in the block (0..15)
fl_mode = DOS_MODE              ; 0 = no file, 1 = reading, 2 = writing (public: the lab bench looks)
fl_sec: .res 1                  ; next block in the cluster
fl_off: .res 2                  ; position in DOS_BUF
fl_didx: .res 1                 ; ... and entry number
sv_idx: .res 1
ff_cnt: .res 1                  ; fat_flush: FAT copies left
zc_cnt: .res 1                  ; zero_clus: blocks left
lmode:  .res 1                  ; K_LOAD: how (0/1/2)
dw_end: .res 1                  ; K_DIRNEXT: the listing has ended
gl_ptr: .res 2                  ; dos_getline: where the next character goes
gl_max: .res 1
gl_len: .res 1
nm11:   .res 11                 ; a name, as stored: "PACMAN  PRG"
dos_sp: .res 1
err_code: .res 1
ld_mode: .res 1
xsave:  .res 1
ysave:  .res 1
redir_in:  .res 1               ; bit 7: K_RDLINE reads lines from the open file (LOAD "X.BAS")
redir_out: .res 1               ; bit 7: K_CHROUT writes to the open file (SAVE "X.BAS")
out_bol:   .res 1               ; output redirection: 1 = at the start of a line, 2 = nothing written yet
run_after: .res 1               ; bit 7: after a redirected LOAD, "type" RUN
boot_pending: .res 1            ; bit 7: "type" RUN"BOOT" at the first prompt
path:   .res 48                 ; the path being worked on, 0-terminated (47 characters at most)

.segment "KERNEL2"      ; (after the C64 corner at $EA31: sw/mirage64.cfg)

; ===========================================================================
; 32-bit helpers. X, Y = variables, as offsets from dv (e.g. ldx #clus-dv).
; ===========================================================================
mov32:  lda dv,y                ; [X] = [Y]
        sta dv,x
        lda dv+1,y
        sta dv+1,x
        lda dv+2,y
        sta dv+2,x
        lda dv+3,y
        sta dv+3,x
        rts

add32:  clc                     ; [X] += [Y]
        lda dv,x
        adc dv,y
        sta dv,x
        lda dv+1,x
        adc dv+1,y
        sta dv+1,x
        lda dv+2,x
        adc dv+2,y
        sta dv+2,x
        lda dv+3,x
        adc dv+3,y
        sta dv+3,x
        rts

sub32:  sec                     ; [X] -= [Y]
        lda dv,x
        sbc dv,y
        sta dv,x
        lda dv+1,x
        sbc dv+1,y
        sta dv+1,x
        lda dv+2,x
        sbc dv+2,y
        sta dv+2,x
        lda dv+3,x
        sbc dv+3,y
        sta dv+3,x
        rts

cmp32:  lda dv,x                ; Z = 1: [X] = [Y]
        cmp dv,y
        bne @r
        lda dv+1,x
        cmp dv+1,y
        bne @r
        lda dv+2,x
        cmp dv+2,y
        bne @r
        lda dv+3,x
        cmp dv+3,y
@r:     rts

inc32:  inc dv,x                ; [X] += 1
        bne @r
        inc dv+1,x
        bne @r
        inc dv+2,x
        bne @r
        inc dv+3,x
@r:     rts

zero32: lda #0                  ; [X] = 0
        sta dv,x
        sta dv+1,x
        sta dv+2,x
        sta dv+3,x
        rts

ones32: lda #$FF                ; [X] = $FFFFFFFF ("nothing")
        bne zero32+2

is0:    lda dv,x                ; Z = 1: [X] = 0
        ora dv+1,x
        ora dv+2,x
        ora dv+3,x
        rts

; C = 1: cluster [X] ends a chain (>= $0FFFFFF8), or isn't a cluster (< 2).
is_end: lda dv+3,x
        and #$0F
        cmp #$0F
        bne @low
        lda dv+2,x
        and dv+1,x
        cmp #$FF
        bne @low
        lda dv,x
        cmp #$F8
        rts                     ; (C from the compare)
@low:   lda dv+3,x
        ora dv+2,x
        ora dv+1,x
        bne @ok
        lda dv,x
        cmp #2
        bcc @bad
@ok:    clc
        rts
@bad:   sec
        rts

; Copy 4 bytes from the DOS_BUF entry at (dptr),y.. to [X] (Y = offset).
ent32:  lda (dptr),y
        sta dv,x
        iny
        lda (dptr),y
        sta dv+1,x
        iny
        lda (dptr),y
        sta dv+2,x
        iny
        lda (dptr),y
        sta dv+3,x
        rts

; An entry's first cluster (high word at 20, low word at 26) -> [X]
ent_clus:
        ldy #26
        lda (dptr),y
        sta dv,x
        iny
        lda (dptr),y
        sta dv+1,x
        ldy #20
        lda (dptr),y
        sta dv+2,x
        iny
        lda (dptr),y
        sta dv+3,x
        rts

; ... and back: [X] -> the entry's first cluster
set_clus:
        ldy #26
        lda dv,x
        sta (dptr),y
        iny
        lda dv+1,x
        sta (dptr),y
        ldy #20
        lda dv+2,x
        sta (dptr),y
        iny
        lda dv+3,x
        sta (dptr),y
        rts

; ===========================================================================
; Errors
; ===========================================================================
dos_fail:
        ldx dos_sp              ; back to whoever called the DOS ...
        txs
        sta err_code            ; (keep A, the error code)
        lda #0
        sta fl_mode             ; ... with no file half-open
        sta redir_in
        sta redir_out
        sta f_dirty             ; (a half-changed FAT block is forgotten, not written)
        ldx #f_lba-dv
        jsr ones32
        lda err_code
        sec
        rts

; A = error code -> A/X = its message
k_errmsg:
        asl
        tay
        lda err_table,y
        ldx err_table+1,y
        rts

; ===========================================================================
; Blocks
; ===========================================================================
; DOS_BUF <- block `blk` (unless it's there already). -> dptr = DOS_BUF
rd_buf: ldx #blk-dv
        ldy #b_lba-dv
        jsr cmp32
        beq buf_ptr
        ldx #b_lba-dv
        ldy #blk-dv
        jsr mov32
        jsr buf_ptr
        jsr sd_read
buf_ptr:
        lda #<DOS_BUF
        sta dptr
        lda #>DOS_BUF
        sta dptr+1
        rts

; DOS_BUF -> block b_lba
wr_buf: ldx #blk-dv
        ldy #b_lba-dv
        jsr mov32
        jsr buf_ptr
        jmp sd_write

; blk = the first block of cluster [X]: data + (cluster - 2) * spc
c2lba:  txa
        tay
        ldx #blk-dv
        jsr mov32
        sec
        lda blk
        sbc #2
        sta blk
        bcs @sh
        lda blk+1
        bne @b1
        lda blk+2
        bne @b2
        dec blk+3
@b2:    dec blk+2
@b1:    dec blk+1
@sh:    ldy shift
        beq @add
@loop:  asl blk
        rol blk+1
        rol blk+2
        rol blk+3
        dey
        bne @loop
@add:   ldx #blk-dv
        ldy #data-dv
        jmp add32

; blk += A (a block within a cluster)
blk_plus:
        clc
        adc blk
        sta blk
        bcc @r
        ldx #blk-dv
        inc blk+1
        bne @r
        inc blk+2
        bne @r
        inc blk+3
@r:     rts

; ===========================================================================
; The FAT
; ===========================================================================
; Make FAT_BUF hold the block with entry `fe`; fptr -> the entry.
fat_entry:
        ldx #fa_t-dv            ; fa_t = fe / 128: the block within the FAT
        ldy #fe-dv
        jsr mov32
        ldy #7
@div:   lsr fa_t+3
        ror fa_t+2
        ror fa_t+1
        ror fa_t
        dey
        bne @div
        ldx #fa_t-dv
        ldy #fat-dv
        jsr add32               ; fa_t = the block on the card
        ldx #fa_t-dv
        ldy #f_lba-dv
        jsr cmp32
        beq @ptr
        jsr fat_flush           ; (the old block first, if it changed)
        ldx #f_lba-dv
        ldy #fa_t-dv
        jsr mov32
        ldx #blk-dv
        jsr mov32
        lda dptr                ; (keep the caller's dptr)
        pha
        lda dptr+1
        pha
        lda #<FAT_BUF
        sta dptr
        lda #>FAT_BUF
        sta dptr+1
        jsr sd_read
        pla
        sta dptr+1
        pla
        sta dptr
@ptr:   lda fe                  ; fptr = FAT_BUF + (fe & 127) * 4
        and #$7F
        asl
        asl
        sta fptr
        lda #0
        rol
        adc #>FAT_BUF
        sta fptr+1
        rts

; fv = FAT[fe] (28 bits)
fat_get:
        jsr fat_entry
        ldy #3
@c:     lda (fptr),y
        sta fv,y
        dey
        bpl @c
        lda fv+3
        and #$0F
        sta fv+3
        rts

; FAT[fe] = fv (keeping the top 4 bits, as the spec says)
fat_set:
        jsr fat_entry
        ldy #3
        lda (fptr),y
        and #$F0
        ora fv+3
        sta (fptr),y
        dey
@c:     lda fv,y
        sta (fptr),y
        dey
        bpl @c
        lda #1
        sta f_dirty
        rts

; Write FAT_BUF back (to every FAT copy) if it changed.
fat_flush:
        lda f_dirty
        beq @r
        lda #0
        sta f_dirty
        lda dptr
        pha
        lda dptr+1
        pha
        ldx #blk-dv
        ldy #f_lba-dv
        jsr mov32
        lda nfats
        sta ff_cnt
@copy:  lda #<FAT_BUF
        sta dptr
        lda #>FAT_BUF
        sta dptr+1
        jsr sd_write
        ldx #blk-dv
        ldy #fatsz-dv
        jsr add32               ; the same block in the next copy
        dec ff_cnt
        bne @copy
        pla
        sta dptr+1
        pla
        sta dptr
@r:     rts

; A free cluster -> fe (marked "end of chain"), linked after `prev` (if not 0).
alloc:  jsr check_next
        ldx #fe-dv
        ldy #next-dv
        jsr mov32
        ldx #t1-dv              ; t1 = how many clusters to look at, at most
        ldy #maxc-dv
        jsr mov32
@look:  jsr fat_get
        ldx #fv-dv
        jsr is0
        beq @found
        ldx #fe-dv
        jsr inc32
        ldy #maxc-dv
        jsr cmp32
        bne @more
        lda #2                  ; past the end: wrap around to cluster 2
        sta fe
        lda #0
        sta fe+1
        sta fe+2
        sta fe+3
@more:  lda t1                  ; t1 -= 1 (24 bits are plenty here)
        bne @d0
        lda t1+1
        bne @d1
        lda t1+2
        bne @d2
        lda #ERR_FULL
        jmp dos_fail
@d2:    dec t1+2
@d1:    dec t1+1
@d0:    dec t1
        jmp @look
@found: ldx #fv-dv              ; FAT[fe] = end of chain
        jsr ones32
        lda #$0F
        sta fv+3
        jsr fat_set
        ldx #next-dv            ; next = fe + 1
        ldy #fe-dv
        jsr mov32
        jsr inc32
        jsr check_next
        lda free                ; free -= 1 (if known)
        and free+1
        and free+2
        and free+3
        cmp #$FF
        beq @link
        lda free
        bne @f0
        lda free+1
        bne @f1
        lda free+2
        bne @f2
        dec free+3
@f2:    dec free+2
@f1:    dec free+1
@f0:    dec free
@link:  ldx #prev-dv            ; FAT[prev] = fe
        jsr is0
        beq @r
        ldx #t0-dv              ; (keep fe)
        ldy #fe-dv
        jsr mov32
        ldx #fv-dv
        jsr mov32
        ldx #fe-dv
        ldy #prev-dv
        jsr mov32
        jsr fat_set
        ldx #fe-dv
        ldy #t0-dv
        jsr mov32
@r:     rts

; Keep `next` inside 2 .. maxc-1 (a stale hint must not point past the card).
check_next:
        ldx #t0-dv              ; t0 = next - maxc: borrow = next < maxc
        ldy #next-dv
        jsr mov32
        ldy #maxc-dv
        jsr sub32
        bcc @lo
        lda #2                  ; too big: start over at 2
        sta next
        lda #0
        sta next+1
        sta next+2
        sta next+3
        rts
@lo:    ldx #next-dv
        jsr is_end              ; < 2?
        bcc @r
        lda #2
        sta next
@r:     rts

; Free the chain starting at cluster fe.
free_chain:
        ldx #fe-dv
        jsr is_end
        bcs @r
        jsr fat_get
        ldx #t0-dv              ; t0 = the next cluster
        ldy #fv-dv
        jsr mov32
        ldx #fv-dv
        jsr zero32
        jsr fat_set
        lda free                ; free += 1 (if known)
        and free+1
        and free+2
        and free+3
        cmp #$FF
        beq @nx
        ldx #free-dv
        jsr inc32
@nx:    ldx #fe-dv
        ldy #t0-dv
        jsr mov32
        jmp free_chain
@r:     rts

; Zero the blocks of cluster fe (a new directory must not hold old data).
zero_clus:
        ldx #b_lba-dv           ; (DOS_BUF won't match any block)
        jsr ones32
        jsr buf_ptr
        lda #0
        tay
@z:     sta DOS_BUF,y
        sta DOS_BUF+256,y
        iny
        bne @z
        ldx #fe-dv
        jsr c2lba
        lda spc
        sta zc_cnt
@w:     jsr buf_ptr
        jsr sd_write
        lda #1
        jsr blk_plus
        dec zc_cnt
        bne @w
        rts

; Remember the free count and the next-free hint in the FSInfo block.
fsinfo_save:
        jsr fat_flush
        ldx #blk-dv
        ldy #fsinfo-dv
        jsr mov32
        jsr rd_buf
        lda DOS_BUF
        cmp #$52                ; "RRaA": really an FSInfo block?
        bne @r
        ldx #3
@c:     lda free,x
        sta DOS_BUF+488,x
        lda next,x
        sta DOS_BUF+492,x
        dex
        bpl @c
        jmp wr_buf
@r:     rts

; ===========================================================================
; Mounting: find the partition, read the boot block and FSInfo
; ===========================================================================
mount:  jsr fat_flush
        jsr sd_init
        ldx #b_lba-dv
        jsr ones32
        ldx #f_lba-dv
        jsr ones32
        ldx #blk-dv
        jsr zero32
        jsr rd_buf
        lda DOS_BUF+$1FE        ; every boot block ends $55 $AA
        cmp #$55
        bne @notfat
        lda DOS_BUF+82          ; "FAT32" at offset 82: no partition table ("superfloppy")
        cmp #'F'
        bne @mbr
        lda DOS_BUF+85
        cmp #'3'
        bne @mbr
        ldx #part-dv
        jsr zero32
        jmp @bpb
@mbr:   ldy #0                  ; the partition table: the first FAT32 partition
@pe:    lda DOS_BUF+$1C2,y      ; type: $0B / $0C = FAT32
        cmp #$0B
        beq @found
        cmp #$0C
        beq @found
        tya
        clc
        adc #16
        tay
        cpy #64
        bne @pe
@notfat:
        lda #ERR_NOTFAT
        jmp dos_fail
@found: ldx #0
@cp:    lda DOS_BUF+$1C6,y      ; its first block
        sta part,x
        iny
        inx
        cpx #4
        bne @cp
        ldx #blk-dv
        ldy #part-dv
        jsr mov32
        jsr rd_buf
@bpb:   lda DOS_BUF+11          ; 512 bytes per block?
        bne @notfat
        lda DOS_BUF+12
        cmp #2
        bne @notfat
        lda DOS_BUF+13          ; blocks per cluster, and its log2
        sta spc
        ldx #0
@log:   lsr
        bcs @logd
        inx
        bne @log
@logd:  stx shift
        lda DOS_BUF+16
        sta nfats
        ldx #3
@bp:    lda DOS_BUF+36,x        ; blocks per FAT
        sta fatsz,x
        lda DOS_BUF+44,x        ; the root directory's cluster
        sta root,x
        lda DOS_BUF+32,x        ; total blocks (-> t1)
        sta t1,x
        dex
        bpl @bp
        lda DOS_BUF+14          ; fat = part + reserved blocks
        sta fat
        lda DOS_BUF+15
        sta fat+1
        lda #0
        sta fat+2
        sta fat+3
        ldx #fat-dv
        ldy #part-dv
        jsr add32
        lda DOS_BUF+48          ; fsinfo = part + its block number
        sta fsinfo
        lda DOS_BUF+49
        sta fsinfo+1
        lda #0
        sta fsinfo+2
        sta fsinfo+3
        ldx #fsinfo-dv
        ldy #part-dv
        jsr add32
        ldx #3                  ; a different card: back to its root directory
        lda #0
        sta t0
@ser:   lda DOS_BUF+67,x
        cmp serial,x
        beq @same
        inc t0
        sta serial,x
@same:  dex
        bpl @ser
        lda t0
        beq @data
        ldx #cwd-dv
        ldy #root-dv
        jsr mov32
@data:  ldx #data-dv            ; data = fat + nfats * fatsz
        ldy #fat-dv
        jsr mov32
        lda nfats
        sta t0
@nf:    ldx #data-dv
        ldy #fatsz-dv
        jsr add32
        dec t0
        bne @nf
        ldx #t0-dv              ; maxc = (total - (data - part)) >> shift + 2
        ldy #data-dv
        jsr mov32
        ldy #part-dv
        jsr sub32
        ldx #t1-dv
        ldy #t0-dv
        jsr sub32
        ldy shift
        beq @mx
@shr:   lsr t1+3
        ror t1+2
        ror t1+1
        ror t1
        dey
        bne @shr
@mx:    ldx #maxc-dv
        ldy #t1-dv
        jsr mov32
        jsr inc32
        jsr inc32
        ldx #free-dv            ; FSInfo: free count, next free (else: unknown / 2)
        jsr ones32
        ldx #next-dv
        jsr zero32
        lda #2
        sta next
        ldx #blk-dv
        ldy #fsinfo-dv
        jsr mov32
        jsr rd_buf
        lda DOS_BUF
        cmp #$52
        bne @done
        ldx #3
@fi:    lda DOS_BUF+488,x
        sta free,x
        lda DOS_BUF+492,x
        sta t0,x
        dex
        bpl @fi
        ldx #next-dv
        ldy #t0-dv
        jsr mov32
        jsr check_next
@done:  rts

; ===========================================================================
; Directories
; ===========================================================================
; Start walking the directory at cluster [X].
dw_begin:
        txa
        tay
        ldx #dw_clus-dv
        jsr mov32
        lda #0
        sta dw_sec
        sta dw_idx
        rts

; Load the current entry's block -> dptr = the entry.
dw_load:
        ldx #dw_clus-dv
        jsr c2lba
        lda dw_sec
        jsr blk_plus
        jsr rd_buf
        lda dw_idx              ; dptr = DOS_BUF + idx * 32
        lsr
        lsr
        lsr
        clc
        adc #>DOS_BUF
        sta dptr+1
        lda dw_idx
        asl
        asl
        asl
        asl
        asl
        sta dptr
        rts

; The block number of the current entry -> sv_lba / sv_idx (to come back to it).
dw_save:
        ldx #dw_clus-dv
        jsr c2lba
        lda dw_sec
        jsr blk_plus
        ldx #sv_lba-dv
        ldy #blk-dv
        jsr mov32
        lda dw_idx
        sta sv_idx
        rts

; Back to the remembered entry: DOS_BUF holds its block, dptr -> it.
sv_load:
        ldx #blk-dv
        ldy #sv_lba-dv
        jsr mov32
        jsr rd_buf
        lda sv_idx
        sta dw_idx
        lsr
        lsr
        lsr
        clc
        adc #>DOS_BUF
        sta dptr+1
        lda sv_idx
        asl
        asl
        asl
        asl
        asl
        sta dptr
        rts

; The next entry. C = 1: the directory's cluster chain has ended.
dw_next:
        inc dw_idx
        lda dw_idx
        cmp #16
        bcc @ok
        lda #0
        sta dw_idx
        inc dw_sec
        lda dw_sec
        cmp spc
        bcc @ok
        lda #0
        sta dw_sec
        ldx #fe-dv
        ldy #dw_clus-dv
        jsr mov32
        jsr fat_get
        ldx #fv-dv
        jsr is_end
        bcs @r
        ldx #dw_clus-dv
        ldy #fv-dv
        jsr mov32
@ok:    clc
@r:     rts

; Find nm11 in the directory at `clus`. C = 0: found, dptr -> its entry.
find:   ldx #clus-dv
        jsr dw_begin
@loop:  jsr dw_load
        ldy #0
        lda (dptr),y
        beq @nf                 ; 0: no more entries
        cmp #$E5                ; deleted
        beq @skip
        ldy #11
        lda (dptr),y
        and #$08                ; a volume label, or a long-name piece
        bne @skip
        ldy #10
@cmp:   lda (dptr),y
        cmp nm11,y
        bne @skip
        dey
        bpl @cmp
        clc
        rts
@skip:  jsr dw_next
        bcc @loop
@nf:    sec
        rts

; A free entry in the directory at `clus` (it grows by a cluster if needed).
; -> dw_* = its position, dptr -> it.
free_slot:
        ldx #clus-dv
        jsr dw_begin
@loop:  jsr dw_load
        ldy #0
        lda (dptr),y
        beq @r
        cmp #$E5
        beq @r
        jsr dw_next
        bcc @loop
        ldx #prev-dv            ; the end: add a cluster to the directory
        ldy #dw_clus-dv
        jsr mov32
        jsr alloc
        jsr zero_clus
        ldx #fe-dv
        jsr dw_begin
        jsr dw_load
@r:     rts

; ===========================================================================
; Paths
; ===========================================================================
; Copy the caller's path (A/X) into `path`.
take_path:
        sta dptr
        stx dptr+1
        ldy #0
@c:     lda (dptr),y
        sta path,y
        beq @r
        iny
        cpy #47
        bne @c
        lda #0
        sta path,y
@r:     rts

; One name at path,y -> nm11 ("." and ".." too). Y stops at the '/' or the 0.
parse_name:
        ldx #10
        lda #' '
@sp:    sta nm11,x
        dex
        bpl @sp
        ldx #0
        lda path,y
        cmp #'.'
        bne @base
        sta nm11                ; "." or ".."
        iny
        lda path,y
        cmp #'.'
        bne @dotend
        sta nm11+1
        iny
@dotend:
        rts
@base:  lda path,y
        beq @end
        cmp #'/'
        beq @end
        cmp #'.'
        beq @ext
        cpx #8
        bcs @bad
        jsr name_char
        sta nm11,x
        inx
        iny
        bne @base
@ext:   cpx #0
        beq @bad
        ldx #8
        iny
@e:     lda path,y
        beq @end
        cmp #'/'
        beq @end
        cpx #11
        bcs @bad
        jsr name_char
        sta nm11,x
        inx
        iny
        bne @e
@end:   cpx #0
        beq @bad
        rts
@bad:   lda #ERR_NAME
        jmp dos_fail

; A character allowed in an 8.3 name -> upper case; else ERR_NAME.
name_char:
        cmp #'a'
        bcc @nl
        cmp #'z'+1
        bcs @nl
        and #$DF
        rts
@nl:    cmp #'0'
        bcc @sym
        cmp #'9'+1
        bcc @ok
        cmp #'A'
        bcc @sym
        cmp #'Z'+1
        bcc @ok
@sym:   stx xsave
        ldx #name_syms_end - name_syms - 1
@s:     cmp name_syms,x
        beq @found
        dex
        bpl @s
        lda #ERR_NAME
        jmp dos_fail
@found: ldx xsave
@ok:    rts

; Follow `path`: -> clus = the directory holding the last name, nm11 = that
; name (all spaces if the path ends there, like "/" or "GAMES/").
resolve:
        ldx #clus-dv
        ldy #cwd-dv
        lda path
        cmp #'/'
        bne @rel
        ldy #root-dv
@rel:   jsr mov32
        ldy #0
        lda path
        cmp #'/'
        bne @next
        iny
@next:  ldx #10                 ; nm11 = spaces
        lda #' '
@sp:    sta nm11,x
        dex
        bpl @sp
        lda path,y
        beq @r
        jsr parse_name
        lda path,y
        beq @r                  ; the last name: done
        iny                     ; a '/': go into that directory
        sty ysave
        jsr into
        ldy ysave
        jmp @next
@r:     rts

; clus = the directory named nm11 inside clus ("." stays, ".." goes up).
into:   lda nm11
        cmp #' '
        beq @r
        cmp #'.'
        bne @find
        lda nm11+1
        cmp #' '
        beq @r                  ; "."
        ldx #clus-dv            ; ".." of the root: stays at the root
        ldy #root-dv
        jsr cmp32
        beq @r
@find:  jsr find
        bcs @nf
        ldy #11
        lda (dptr),y
        and #$10
        beq @nf
        ldx #clus-dv
        jsr ent_clus
        jsr is0                 ; (".." of a directory in the root says 0)
        bne @r
        ldx #clus-dv
        ldy #root-dv
        jsr mov32
@r:     rts
@nf:    lda #ERR_NOTFOUND
        jmp dos_fail

fail_name:
        lda #ERR_NAME
        jmp dos_fail
fail_nf:
        lda #ERR_NOTFOUND
        jmp dos_fail
fail_isdir:
        lda #ERR_ISDIR
        jmp dos_fail
fail_exists:
        lda #ERR_EXISTS
        jmp dos_fail

; ===========================================================================
; Files
; ===========================================================================
; K_OPEN: A/X = path, Y = 0 read / 1 write
k_open: jsr save_ret
        lda #0
        sta fl_mode
        ldy ld_mode
        jsr open_int
        clc
        rts

save_ret:                       ; (an entry point's own: stack, path, mount, resolve)
        pha
        txa
        pha
        tsx                     ; dos_sp = the stack as our caller left it
        inx
        inx
        inx
        inx
        stx dos_sp
        pla
        tax
        pla
        sty ld_mode
        jsr take_path
        jsr mount
        jmp resolve

; Open nm11 in clus. ld_mode: 0 read, 1 write.
open_int:
        lda nm11
        cmp #' '
        beq @name
        lda ld_mode
        bne @write
        jsr find                ; ---- read
        bcs @nf
        ldy #11
        lda (dptr),y
        and #$10
        bne @dir
        ldx #fl_first-dv
        jsr ent_clus
        ldx #fl_clus-dv
        ldy #fl_first-dv
        jsr mov32
        ldx #fl_size-dv
        ldy #28
        jsr ent32
        ldx #fl_pos-dv
        jsr zero32
        lda #0
        sta fl_sec
        sta fl_off
        lda #2                  ; fl_off = 512: "load a block first"
        sta fl_off+1
        lda #1
        sta fl_mode
        rts
@name:  jmp fail_name
@nf:    jmp fail_nf
@dir:   jmp fail_isdir
@write: jsr find                ; ---- write: replace, or create
        bcs @new
        ldy #11
        lda (dptr),y
        and #$10
        bne @dir
        ldx #fe-dv              ; free the old contents
        jsr ent_clus
        jsr dw_save
        jsr free_chain
        jsr sv_load
        jmp @entry
@new:   jsr free_slot
        jsr dw_save
        ldy #31                 ; a fresh entry: name, "archive", a date
@clr:   lda #0
        sta (dptr),y
        dey
        bpl @clr
        ldy #10
@nm:    lda nm11,y
        sta (dptr),y
        dey
        bpl @nm
        ldy #11
        lda #$20
        sta (dptr),y
        jsr set_date
@entry: ldx #t0-dv              ; cluster 0, size 0 (until K_CLOSE)
        jsr zero32
        jsr set_clus
        ldy #28
        lda #0
@sz:    sta (dptr),y
        iny
        cpy #32
        bne @sz
        jsr wr_buf
        ldx #fl_dlba-dv
        ldy #sv_lba-dv
        jsr mov32
        lda sv_idx
        sta fl_didx
        ldx #fl_first-dv
        jsr zero32
        ldx #fl_clus-dv
        jsr zero32
        ldx #fl_pos-dv
        jsr zero32
        lda #0
        sta fl_off
        sta fl_off+1
        sta fl_sec
        ldx #b_lba-dv           ; DOS_BUF now collects the file's bytes
        jsr ones32
        lda #2
        sta fl_mode
        rts

; Created/written: 2026-01-01 (the Mirage 64 has no clock yet).
set_date:
        lda #<FAT_DATE
        ldy #16
        sta (dptr),y
        ldy #18
        sta (dptr),y
        ldy #24
        sta (dptr),y
        lda #>FAT_DATE
        ldy #17
        sta (dptr),y
        ldy #19
        sta (dptr),y
        ldy #25
        sta (dptr),y
        rts
FAT_DATE = ((2026 - 1980) << 9) | (1 << 5) | 1

; K_READ: -> A; C = 1 at the end (A = 0) or on an error (A = code). X, Y kept.
k_read: stx xsave
        sty ysave
        tsx
        stx dos_sp
        jsr getc
        ldx xsave
        ldy ysave
        clc
        rts

getc:   lda fl_mode
        cmp #1
        beq @open
        lda #ERR_NOTOPEN
        jmp dos_fail
@open:  ldx #fl_pos-dv          ; at the end?
        ldy #fl_size-dv
        jsr cmp32
        bne @more
        pla                     ; (return C = 1 straight to k_read's caller)
        pla
        ldx xsave
        ldy ysave
        lda #0
        sec
        rts
@more:  lda fl_off+1
        cmp #2
        bne @have
        lda fl_sec              ; a new block: in the next cluster?
        cmp spc
        bne @blk
        ldx #fe-dv
        ldy #fl_clus-dv
        jsr mov32
        jsr fat_get
        ldx #fl_clus-dv
        ldy #fv-dv
        jsr mov32
        lda #0
        sta fl_sec
@blk:   ldx #fl_clus-dv
        jsr c2lba
        lda fl_sec
        jsr blk_plus
        ldx #fl_blk-dv
        ldy #blk-dv
        jsr mov32
        inc fl_sec
        lda #0
        sta fl_off
        sta fl_off+1
@have:  ldx #blk-dv             ; (other DOS calls may have used DOS_BUF)
        ldy #fl_blk-dv
        jsr mov32
        jsr rd_buf
        lda fl_off
        sta dptr
        lda fl_off+1
        clc
        adc #>DOS_BUF
        sta dptr+1
        ldy #0
        lda (dptr),y
        inc fl_off
        bne @p
        inc fl_off+1
@p:     ldx #fl_pos-dv
        jsr inc32
        rts

; K_WRITE: the byte in A. X, Y kept.
k_write:
        stx xsave
        sty ysave
        tsx
        stx dos_sp
        jsr putc
        ldx xsave
        ldy ysave
        clc
        rts

putc:   ldx fl_mode
        cpx #2
        beq @open
        lda #ERR_NOTOPEN
        jmp dos_fail
@open:  ldx fl_off
        ldy fl_off+1
        bne @hi
        sta DOS_BUF,x
        beq @inc
@hi:    sta DOS_BUF+256,x
@inc:   ldx #fl_pos-dv
        jsr inc32
        inc fl_off
        bne @r
        inc fl_off+1
        lda fl_off+1
        cmp #2
        beq flush_data
@r:     rts

; DOS_BUF full (or the file is closing): write it to the file's next block.
flush_data:
        ldx #fl_clus-dv         ; a new cluster needed? (none yet, or this one is full)
        jsr is0
        beq @alloc
        lda fl_sec
        cmp spc
        bne @write
@alloc: ldx #prev-dv
        ldy #fl_clus-dv
        jsr mov32
        jsr alloc
        ldx #fl_clus-dv
        ldy #fe-dv
        jsr mov32
        ldx #fl_first-dv
        jsr is0
        bne @first
        ldy #fe-dv
        jsr mov32
@first: lda #0
        sta fl_sec
@write: ldx #fl_clus-dv
        jsr c2lba
        lda fl_sec
        jsr blk_plus
        jsr buf_ptr
        jsr sd_write
        inc fl_sec
        lda #0
        sta fl_off
        sta fl_off+1
        ldx #b_lba-dv
        jmp ones32

; K_CLOSE
k_close:
        tsx
        stx dos_sp
        jsr close_int
        clc
        rts

close_int:
        lda fl_mode
        cmp #2
        bne @done
        lda fl_off              ; the last, partly filled block
        ora fl_off+1
        beq @entry
        lda #0
@pad:   jsr pad_byte            ; (zeros after the end: tidy, not needed)
        lda fl_off+1
        cmp #2
        bne @pad
        ; (flush_data ran when it filled up)
@entry: lda fl_didx              ; the directory entry: first cluster + size
        sta sv_idx
        ldx #sv_lba-dv
        ldy #fl_dlba-dv
        jsr mov32
        jsr sv_load
        ldx #fl_first-dv
        jsr set_clus
        ldy #28
        ldx #0
@sz:    lda fl_pos,x
        sta (dptr),y
        iny
        inx
        cpx #4
        bne @sz
        jsr wr_buf
        jsr fsinfo_save
@done:  lda #0
        sta fl_mode
        rts

pad_byte:                       ; a 0 into DOS_BUF (without counting it in the size)
        ldx fl_off
        ldy fl_off+1
        bne @hi
        sta DOS_BUF,x
        beq @inc
@hi:    sta DOS_BUF+256,x
@inc:   inc fl_off
        bne @r
        inc fl_off+1
        lda fl_off+1
        cmp #2
        bne @r
        jsr flush_data
        lda #2                  ; (make the caller's loop stop)
        sta fl_off+1
@r:     lda #0
        rts

; ===========================================================================
; Whole files: LOAD, SAVE, VLOAD
; ===========================================================================
; K_LOAD: A/X = path, Y = 0 (.PRG, its own address) / 1 (.PRG, to DOS_ADDR) / 2 (raw, to DOS_ADDR)
k_load: jsr save_ret
        lda ld_mode
        sta lmode
        lda #0                  ; open it for reading
        sta ld_mode
        jsr open_int
        lda lmode
        cmp #2
        beq @go
        ldx #fl_pos-dv          ; a .PRG needs its 2 address bytes
        ldy #fl_size-dv
        lda fl_size+1
        ora fl_size+2
        ora fl_size+3
        bne @hdr
        lda fl_size
        cmp #2
        bcs @hdr
        jmp fail_nf             ; (shorter than 2 bytes: not a .PRG)
@hdr:   jsr getc
        sta t0
        jsr getc
        sta t0+1
        lda lmode
        bne @go
        lda t0
        sta DOS_ADDR
        lda t0+1
        sta DOS_ADDR+1
@go:    lda DOS_ADDR
        sta ld_ptr
        lda DOS_ADDR+1
        sta ld_ptr+1
@byte:  ldx #fl_pos-dv
        ldy #fl_size-dv
        jsr cmp32
        beq @end
        jsr ld_check
        jsr getc
        ldx ld_ptr
        stx fptr
        ldx ld_ptr+1
        stx fptr+1
        ldy #0
        sta (fptr),y
        inc ld_ptr
        bne @byte
        inc ld_ptr+1
        jmp @byte
@end:   lda ld_ptr
        sta DOS_END
        lda ld_ptr+1
        sta DOS_END+1
        lda #0
        sta fl_mode
        clc
        rts

; May a byte go to ld_ptr? Not into the I/O page, the ROMs or the DOS's memory.
ld_check:
        lda ld_ptr+1
        cmp #>DOS_RAM
        bcc @ok                 ; $0000-$9AFF
        cmp #$C0
        bcc @no                 ; $9B00-$BFFF: the DOS, BASIC ROM
        cmp #$D0
        bcc @ok                 ; $C000-$CFFF
@no:    lda #ERR_NOROOM
        jmp dos_fail
@ok:    rts

; K_SAVE: A/X = path; DOS_ADDR .. DOS_END-1 -> a .PRG
k_save: ldy #1
        jsr save_ret
        jsr open_int
        lda DOS_ADDR
        jsr putc
        lda DOS_ADDR+1
        jsr putc
        lda DOS_ADDR
        sta ld_ptr
        lda DOS_ADDR+1
        sta ld_ptr+1
@byte:  lda ld_ptr
        cmp DOS_END
        bne @put
        lda ld_ptr+1
        cmp DOS_END+1
        beq @end
@put:   lda ld_ptr
        sta fptr
        lda ld_ptr+1
        sta fptr+1
        ldy #0
        lda (fptr),y
        jsr putc
        inc ld_ptr
        bne @byte
        inc ld_ptr+1
        jmp @byte
@end:   jsr close_int
        clc
        rts

; K_VLOAD: A/X = path, DOS_ADDR = video address (17 bits) -> into video memory
k_vload:
        ldy #0
        jsr save_ret
        jsr open_int
        lda DOS_ADDR            ; video port 0, step 1
        sta VID_ADDR_L
        lda DOS_ADDR+1
        sta VID_ADDR_M
        lda DOS_ADDR+2
        and #1
        ora #$10
        sta VID_ADDR_H
@byte:  ldx #fl_pos-dv
        ldy #fl_size-dv
        jsr cmp32
        beq @end
        jsr getc
        sta VID_DATA
        jmp @byte
@end:   lda #0
        sta fl_mode
        clc
        rts

; ===========================================================================
; Directories: list, change, make, delete, rename
; ===========================================================================
; K_DIROPEN: A/X = path ("" = the current directory)
k_diropen:
        ldy #0
        jsr save_ret
        jsr into                ; (a path naming a directory: go into it)
        ldx #clus-dv
        jsr dw_begin
        lda #0
        sta dw_end
        clc
        rts

; K_DIRNEXT: -> DOS_NAME / DOS_SIZE / DOS_ATTR; C = 1 at the end (DOS_SIZE = KB free)
k_dirnext:
        tsx
        stx dos_sp
        lda dw_end
        bne @end
@loop:  jsr dw_load
        ldy #0
        lda (dptr),y
        beq @end
        cmp #$E5
        beq @skip
        cmp #'.'
        beq @skip
        ldy #11
        lda (dptr),y
        and #$08
        bne @skip
        lda (dptr),y            ; this one
        sta DOS_ATTR
        ldy #28
        ldx #0
@sz:    lda (dptr),y
        sta DOS_SIZE,x
        iny
        inx
        cpx #4
        bne @sz
        ldy #0                  ; "NAME    EXT" -> "NAME.EXT"
        ldx #0
@n:     lda (dptr),y
        cmp #' '
        beq @ne
        sta DOS_NAME,x
        inx
@ne:    iny
        cpy #8
        bne @n
        ldy #8
        lda (dptr),y
        cmp #' '
        beq @z
        lda #'.'
        sta DOS_NAME,x
        inx
@x:     lda (dptr),y
        cmp #' '
        beq @xe
        sta DOS_NAME,x
        inx
@xe:    iny
        cpy #11
        bne @x
@z:     lda #0
        sta DOS_NAME,x
        jsr dw_next             ; (ready for the next call; at the end, the next call says so)
        rol dw_end              ; (C = 1: the chain ended)
        clc
        rts
@skip:  jsr dw_next
        bcc @loop
@end:   ldx #3                  ; free space in KB: free * spc / 2
@fr:    lda free,x
        sta DOS_SIZE,x
        dex
        bpl @fr
        ldy shift
        beq @half
@sh:    asl DOS_SIZE
        rol DOS_SIZE+1
        rol DOS_SIZE+2
        rol DOS_SIZE+3
        dey
        bne @sh
@half:  lsr DOS_SIZE+3
        ror DOS_SIZE+2
        ror DOS_SIZE+1
        ror DOS_SIZE
        lda #0                  ; A = 0: the end, not an error
        sec
        rts

; K_CHDIR: A/X = path
k_chdir:
        ldy #0
        jsr save_ret
        jsr into
        ldx #cwd-dv
        ldy #clus-dv
        jsr mov32
        clc
        rts

; K_MKDIR: A/X = path
k_mkdir:
        ldy #0
        jsr save_ret
        lda nm11
        cmp #' '
        beq @bad
        cmp #'.'
        bne @ok
@bad:   jmp fail_name
@ok:    jsr find
        bcs @new
        jmp fail_exists
@new:   jsr free_slot
        jsr dw_save
        ldx #prev-dv            ; a cluster for it ...
        jsr zero32
        jsr alloc
        jsr zero_clus           ; ... empty, but for "." and ".."
        ldy #10
        lda #' '
@sp:    sta DOS_BUF,y
        sta DOS_BUF+32,y
        dey
        bpl @sp
        lda #'.'
        sta DOS_BUF
        sta DOS_BUF+32
        sta DOS_BUF+33
        lda #$10
        sta DOS_BUF+11
        sta DOS_BUF+32+11
        jsr buf_ptr
        ldx #fe-dv              ; "." = itself
        jsr set_clus
        lda #<(DOS_BUF+32)
        sta dptr
        ldx #t0-dv              ; ".." = the parent (0 = the root)
        ldy #clus-dv
        jsr mov32
        ldy #root-dv
        jsr cmp32
        bne @up
        jsr zero32
@up:    jsr set_clus
        ldx #fe-dv
        jsr c2lba
        jsr buf_ptr
        jsr sd_write
        ldx #b_lba-dv
        jsr ones32
        jsr sv_load             ; its entry in the parent
        ldy #31
        lda #0
@clr:   sta (dptr),y
        dey
        bpl @clr
        ldy #10
@nm:    lda nm11,y
        sta (dptr),y
        dey
        bpl @nm
        ldy #11
        lda #$10
        sta (dptr),y
        jsr set_date
        ldx #fe-dv
        jsr set_clus
        jsr wr_buf
        jsr fsinfo_save
        clc
        rts
; K_DELETE: A/X = path (a file, or an empty directory)
k_delete:
        ldy #0
        jsr save_ret
        jsr find
        bcs @nf
        jsr dw_save
        ldx #prev-dv            ; (the walk below uses fe: keep the cluster in prev)
        jsr ent_clus
        ldy #11
        lda (dptr),y
        and #$10
        beq @free
        ldx #prev-dv            ; a directory: must be empty (after "." and "..")
        jsr dw_begin
        lda #2
        sta dw_idx
@chk:   jsr dw_load
        ldy #0
        lda (dptr),y
        beq @free
        cmp #$E5
        bne @full
        jsr dw_next
        bcc @chk
@free:  ldx #fe-dv
        ldy #prev-dv
        jsr mov32
        jsr free_chain
        jsr sv_load
        ldy #0
        lda #$E5                ; "deleted"
        sta (dptr),y
        jsr wr_buf
        jsr fsinfo_save
        clc
        rts
@nf:    jmp fail_nf
@full:  lda #ERR_NOTEMPTY
        jmp dos_fail

; K_RENAME: A/X = path, DOS_ARG = the new name
k_rename:
        ldy #0
        jsr save_ret
        jsr find
        bcc @found
        jmp fail_nf
@found: jsr dw_save
        lda DOS_ARG             ; the new name, into nm11
        ldx DOS_ARG+1
        jsr take_path
        ldy #0
        jsr parse_name
        jsr find
        bcs @free
        jmp fail_exists
@free:  jsr sv_load
        ldy #10
@nm:    lda nm11,y
        sta (dptr),y
        dey
        bpl @nm
        jsr wr_buf
        clc
        rts

; ===========================================================================
; Redirection: LOAD "X.BAS" types a file in; SAVE "X.BAS" lists into one
; ===========================================================================
; A line from the open file for K_RDLINE: A/X = buffer, Y = max length.
; -> X = length, C = 0; C = 1 when the file has ended (it's closed then).
dos_getline:
        sta gl_ptr
        stx gl_ptr+1
        sty gl_max
        lda #0
        sta gl_len
@c:     jsr k_read
        bcs @eof
        cmp #LF
        beq @line
        cmp #CR
        beq @c
        ldx gl_len
        cpx gl_max
        bcs @c                  ; (too long: drop the rest)
        ldx gl_ptr              ; (fptr: k_read may have used it for the FAT)
        stx fptr
        ldx gl_ptr+1
        stx fptr+1
        ldy #0
        sta (fptr),y
        inc gl_ptr
        bne @n
        inc gl_ptr+1
@n:     inc gl_len
        bne @c
@eof:   lda gl_len
        bne @line
        jsr k_close
        lda #0
        sta redir_in
        sec
        rts
@line:  ldx gl_len
        clc
        rts

; A character to the open file (K_CHROUT, during SAVE "X.BAS"). Tidies LIST's
; output: no CR (just LF), no blank first line, no space before line numbers.
dos_putc:
        cmp #CR
        beq @r
        ldx out_bol
        cpx #2
        bne @started
        cmp #LF                 ; nothing written yet: skip LIST's first new line
        beq @r
@started:
        cpx #0
        beq @put
        cmp #' '                ; at a line start: the space LIST puts before the number
        beq @skip
@put:   ldx #0
        cmp #LF
        bne @w
        ldx #1
@w:     stx out_bol
        jmp k_write
@skip:  lda #0
        sta out_bol
@r:     rts

; End of SAVE "X.BAS": a final new line, close.
dos_out_close:
        lda #0
        sta redir_out
        lda out_bol
        bne @c
        lda #LF
        jsr k_write
@c:     jmp k_close

; At power-on: is there a BOOT.PRG or BOOT.BAS on the card? Then "type"
; RUN "BOOT" at the first prompt.
dos_boot:
        lda #0
        sta boot_pending
        sta redir_in
        sta redir_out
        tsx
        stx dos_sp
        lda #<boot_name
        ldx #>boot_name
        jsr take_path
        jsr mount
        jsr resolve
        jsr find
        bcc @yes
        lda #'B'                ; BOOT.PRG not there: BOOT.BAS?
        sta nm11+8
        lda #'A'
        sta nm11+9
        lda #'S'
        sta nm11+10
        jsr find
        bcs @no
@yes:   lda #$80
        sta boot_pending
@no:    clc
        rts

.segment "KDATA"
boot_name:
        .byte "/BOOT.PRG", 0
name_syms:
        .byte "!#$%&'()-@^_`{}~"
name_syms_end:

err_table:
        .word msg_ok, msg_nocard, msg_card, msg_notfat, msg_notfound, msg_full, msg_exists
        .word msg_name, msg_isdir, msg_notempty, msg_notopen, msg_noroom
msg_ok:       .byte "OK", 0
msg_nocard:   .byte "NO CARD", 0
msg_card:     .byte "CARD ERROR", 0
msg_notfat:   .byte "NOT FAT32", 0
msg_notfound: .byte "FILE NOT FOUND", 0
msg_full:     .byte "DISK FULL", 0
msg_exists:   .byte "FILE EXISTS", 0
msg_name:     .byte "BAD FILE NAME", 0
msg_isdir:    .byte "DIRECTORY", 0
msg_notempty: .byte "DIRECTORY NOT EMPTY", 0
msg_notopen:  .byte "FILE NOT OPEN", 0
msg_noroom:   .byte "NO ROOM", 0

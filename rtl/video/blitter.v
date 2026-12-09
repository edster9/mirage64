// ============================================================================
// Mirage 64 — blitter.v: the blitter at $D800 (Phase 17: stages 1, 2 and 3)
// ============================================================================
// A blitter draws into video memory by itself while the CPU goes on with its
// work. The CPU describes a job in the registers below and writes GO; the
// blitter does the rest, a byte a clock when video memory has time for it.
// (The name comes from "bit block transfer"; the Amiga's made it famous.)
//
// Three kinds of job (MODE bits 3-2):
//
// RECT (stage 1): a rectangle of WIDTH x HEIGHT bytes:
//     for each of HEIGHT rows:
//         for each of WIDTH bytes:
//             video memory[d] = (FILL: VALUE, COPY: the source byte at s >> 8)
//             d += DSTEP          s += SSTEP        (along the row)
//         next row: d = row start + DROW,  s = row start + SROW
//   The destination steps by any amount: DSTEP 1 walks across a row of a
//   picture, 160 (or 320) walks DOWN a column. The source is an address with an
//   8-bit fraction ("16.8 fixed point"), so its step may be 1, or 0.37, or 2.5:
//   the same job then shrinks or stretches what it copies. One engine does a
//   fill, a copy, a mirror image (negative steps), a texture column stretched
//   to a wall's height (MAZE3D) and a stretched or shrunk rectangle.
//   The source is main RAM, or (stage 3, SRCV) video memory itself: a sheet of
//   tiles or images there, a clean copy of a background, a picture to scroll.
//
// LINE (stage 2): WIDTH pixels of VALUE, Bresenham's way (as SPIN3D draws them):
//     for each of WIDTH pixels:
//         video memory[d] = VALUE
//         e -= EMIN;  if e < 0: e += EMAJ, d += DROW    (a step sideways)
//         d += DSTEP                                      (along the line)
//   The CPU picks the direction: DSTEP the step along (+-1 for a flat line,
//   +-320 for a steep one), DROW the step sideways, EMIN / EMAJ the line's
//   small and big extent, ERR (e) where the error starts (big / 2).
//
// SPANS (stage 2): a filled shape, one run of VALUE a row, its ends read from
// four tables in main RAM (as SPIN3D's face filler keeps them): for HEIGHT rows,
//     left  = RAM[t] + 256 x RAM[t + 256]      (t = SRC's address, one a row)
//     right = RAM[t + 512] + 256 x RAM[t + 768]
//     if right >= left: video memory[row + left .. row + right] = VALUE
//     next row: row += DROW, t += 1
//   DST is the first row's start (x = 0); left and right are bytes from it.
//
// Pixels of 4 bits (stage 3: a byte holds two, the left one in the high half):
//   TRANS4  a source pixel equal to VALUE's low 4 bits is see-through: the
//           destination's pixel stays (the blitter reads the destination byte
//           and writes it back with the other pixel changed)
//   SWAP4   the two pixels of each source byte change places: with a negative
//           SSTEP, an image of 4-bit pixels comes out mirrored
//
// Main RAM (all 64 KB of it, also under the ROMs) is read through the block
// RAMs' second port: the CPU never waits for the blitter, and graphics need no
// copying into the video chip first. A byte is just a byte: one pixel at 8 bits
// per pixel, or two at 4 (the program decides what it means).
//
// Registers ($D800 + n; keep their values: a program changes only what differs):
//   0-2   DST     destination, video memory address (17 bits: bit 0 of reg 2 = bit 16)
//   3-4   DSTEP   added to the destination after each byte (signed 16 bits)
//   5-6   DROW    RECT, SPANS: added to the row's start for the next row;
//                 LINE: the step sideways (signed 16 bits)
//   7-9   SRC     the source address x 256 (reg 7: the fraction, 8-9: the address;
//                 bit 16 for video memory: reg 29); SPANS: the left ends' low bytes,
//                 row 0 (the other three tables follow one, two and three pages on)
//   10-12 SSTEP   added to the source after each byte (signed: 16.8, reg 12 bit 7 the sign)
//   13-15 SROW    added to the row's start for the next row (signed 16.8)
//   16-17 WIDTH   bytes in a row; LINE: pixels (0 = no job)
//   18-19 HEIGHT  rows (0 = no job; LINE: ignored)
//   20    VALUE   FILL, LINE, SPANS: the byte; COPY with TRANS: the byte that is NOT
//                 written; with TRANS4: the see-through pixel (low 4 bits)
//   21    MODE    bit 0: 0 FILL, 1 COPY; bit 1 TRANS (COPY: skip bytes equal to VALUE);
//                 bits 3-2: 0 RECT, 1 LINE, 2 SPANS; COPY: bit 4 SRCV (the source is
//                 video memory), bit 5 TRANS4, bit 6 SWAP4
//   22    W: GO (any value): start the job. If the blitter is still busy with the
//            last one, the CPU waits until it can start (nothing is lost).
//         R: STATUS: bit 7 = busy (a job is running or its last bytes are on
//            their way), bit 6 = a GO is waiting
//   23-24 ERR     LINE: the error at the start (signed 16 bits)
//   25-26 EMIN    LINE: taken from the error each pixel
//   27-28 EMAJ    LINE: added back when the error goes below 0
//   29    SRCB    bit 0: bit 16 of the source address (SRCV)
//   30    SRFRAC  RECT: a fraction of a source row, added up each destination row (x 1/256) ...
//   31    SRSTRIDE ... and when it goes past a whole row, the source moves this many more
//                 bytes (an image's row length): with SROW = the whole rows x the row
//                 length, a source of R rows stretches or shrinks exactly onto any height
//                 (SROW alone can only step by whole bytes: a fraction of a row would land
//                 in the middle of the next one)
//   (the page $D800-$D8FF repeats these 32)
// The job takes a copy of the registers when it starts: the CPU can set up the
// next one while this one runs. Lines and spans draw no further than told: the
// CPU keeps them inside the picture.
//
// How a byte goes (stage 3's pipeline): the engine walks the job and, for each
// byte, notes where it goes (the "entry" queue) and asks for what it needs: the
// source byte (main RAM: the next clock; video memory: some clocks later), the
// destination byte (TRANS4). Video memory answers in the order asked, so the
// answers find their bytes by themselves. A byte whose answers are all in is
// finished (transparency, swapping) and joins the queue of writes. A job that
// reads video memory starts only once every earlier write is done: it sees what
// the jobs before it drew. Inside one job, a copy whose source and destination
// overlap must walk away from the overlap (as memmove does).
//
// Video memory: the blitter asks last, after the CPU's data ports, the layers
// and the sprites (video.v). It doesn't reach the chip's internal memories
// (font, palette, sprite attributes at $1E000 and up): its writes there go to
// video memory, under them, and its reads come from there too.
// ============================================================================

`default_nettype none

module blitter #(
    parameter ENABLE = 1                // 0: left out (registers read 0, GO does nothing)
) (
    input  wire        clk,
    input  wire        reset,
    // The CPU's registers at $D800
    input  wire        en,              // the CPU's clock enable (reads are registered on it)
    input  wire [4:0]  addr,
    input  wire        we,              // a write to $D8xx (one clock, already gated by en)
    input  wire [7:0]  din,
    output reg  [7:0]  dout,
    output wire        hold,            // a GO waits for the running job: the CPU waits
    // The main RAM's second port (ram.v): the address now, the byte on the next clock
    output wire        ram_en,
    output wire [15:0] ram_addr,
    input  wire [7:0]  ram_data,
    // Video memory, through the video chip
    output wire        vreq,
    output wire        vwe,             // 1: a write (vdata), 0: a read (answered on vrvalid)
    output wire [16:0] vaddr,
    output wire [7:0]  vdata,
    input  wire        vgrant,          // our request was taken on this clock
    input  wire        vrvalid,         // an answer to one of our reads (in order)
    input  wire [7:0]  vrdata
);
    // ---- The registers -----------------------------------------------------------
    reg [16:0] r_dst;
    reg [15:0] r_dstep, r_drow, r_width, r_height, r_err, r_emin, r_emaj;
    reg [23:0] r_src, r_sstep, r_srow;
    reg        r_srcb;
    reg [7:0]  r_srfrac, r_srstride;
    reg [7:0]  r_value;
    reg [6:0]  r_mode;
    reg        pend;                    // a GO is waiting for the running job (or earlier writes)

    wire go = we && (addr == 5'd22);
    always @(posedge clk) begin
        if (we) case (addr)
            5'd0:  r_dst[7:0]      <= din;
            5'd1:  r_dst[15:8]     <= din;
            5'd2:  r_dst[16]       <= din[0];
            5'd3:  r_dstep[7:0]    <= din;
            5'd4:  r_dstep[15:8]   <= din;
            5'd5:  r_drow[7:0]     <= din;
            5'd6:  r_drow[15:8]    <= din;
            5'd7:  r_src[7:0]      <= din;
            5'd8:  r_src[15:8]     <= din;
            5'd9:  r_src[23:16]    <= din;
            5'd10: r_sstep[7:0]    <= din;
            5'd11: r_sstep[15:8]   <= din;
            5'd12: r_sstep[23:16]  <= din;
            5'd13: r_srow[7:0]     <= din;
            5'd14: r_srow[15:8]    <= din;
            5'd15: r_srow[23:16]   <= din;
            5'd16: r_width[7:0]    <= din;
            5'd17: r_width[15:8]   <= din;
            5'd18: r_height[7:0]   <= din;
            5'd19: r_height[15:8]  <= din;
            5'd20: r_value         <= din;
            5'd21: r_mode          <= din[6:0];
            5'd23: r_err[7:0]      <= din;
            5'd24: r_err[15:8]     <= din;
            5'd25: r_emin[7:0]     <= din;
            5'd26: r_emin[15:8]    <= din;
            5'd27: r_emaj[7:0]     <= din;
            5'd28: r_emaj[15:8]    <= din;
            5'd29: r_srcb          <= din[0];
            5'd30: r_srfrac        <= din;
            5'd31: r_srstride      <= din;
            default: ;
        endcase
        if (reset) begin
            r_dst <= 17'd0;   r_dstep <= 16'd1;  r_drow <= 16'd0;
            r_src <= 24'd0;   r_sstep <= 24'h000100;  r_srow <= 24'd0;  r_srcb <= 1'b0;
            r_srfrac <= 8'd0; r_srstride <= 8'd0;
            r_width <= 16'd0; r_height <= 16'd0; r_value <= 8'd0; r_mode <= 7'd0;
            r_err <= 16'd0;   r_emin <= 16'd0;   r_emaj <= 16'd0;
        end
    end

    // ---- The job: its own copy of the registers, and where it is ------------------
    localparam [1:0] OP_RECT = 2'd0, OP_LINE = 2'd1, OP_SPANS = 2'd2;
    reg        run;                     // bytes still to issue (or a row's table to read)
    reg [1:0]  op;
    reg [16:0] d, d_row;
    reg [24:0] s, s_row;                // the source x 256 (17 bits of address: video memory)
    reg [15:0] x_left, y_left;          // bytes left in this row (counting the current one), rows left
    reg [15:0] j_dstep, j_drow, j_width, j_emin, j_emaj;
    reg [15:0] e;                       // LINE: the error
    reg [24:0] j_sstep, j_srow;
    reg [7:0]  j_value;
    reg [7:0]  j_srfrac, j_srstride, racc;   // RECT: the rows' fraction, added up in racc
    reg        j_copy, j_trans, j_srcv, j_t4, j_sw4;
    // SPANS: a row's table entries: 4 reads (low/high of left/right), then the run
    reg        sp_read;                 // reading the tables (not yet filling this row)
    reg [2:0]  sp_n, sp_got;            // reads asked for, bytes arrived (0..4)
    reg        sp_rd_on;                // a table byte arrives this clock ...
    reg [1:0]  sp_rd_i;                 // ... which one
    reg [7:0]  sp_b [0:3];              // left lo, left hi, right lo, right hi

    // ---- The pipeline (see above) ------------------------------------------------
    // Entries: one a byte, in order: where it goes, its source byte (or the fill
    // value), the destination byte (TRANS4), what it still waits for, how it is finished
    reg [16:0] en_dst  [0:7];
    reg [7:0]  en_sb   [0:7];
    reg [7:0]  en_db   [0:7];
    reg [7:0]  en_key  [0:7];
    reg        en_ws   [0:7];           // waiting for the source byte
    reg        en_wd   [0:7];           // waiting for the destination byte
    reg [2:0]  en_how  [0:7];           // {SWAP4, TRANS4, TRANS}
    reg [2:0]  en_wp, en_rp;
    reg [3:0]  en_cnt;
    // Reads of video memory waiting to be asked, and the answers still due (each
    // answer: which entry, and whether it is that entry's destination byte)
    reg [16:0] rq_a    [0:7];
    reg [2:0]  rq_wp, rq_rp;
    reg [3:0]  rq_cnt;
    reg [3:0]  an_t    [0:15];          // {is the destination, entry}
    reg [3:0]  an_wp, an_rp;
    reg [4:0]  an_cnt;
    // Writes waiting for video memory: {address, byte}, in order
    reg [24:0] wq      [0:3];
    reg [1:0]  wq_wp, wq_rp;
    reg [2:0]  wq_cnt;
    // A main RAM source byte arrives the clock after it was asked for
    reg        ram_on;
    reg [2:0]  ram_idx;

    wire drained = (en_cnt == 4'd0) && (rq_cnt == 4'd0) && (an_cnt == 5'd0) && (wq_cnt == 3'd0) && !ram_on;
    wire busy  = run | !drained;
    wire filling = run && !(op == OP_SPANS && sp_read);

    // what this job's bytes need: a copy's source (RAM or video memory), the destination (TRANS4)
    wire need_vs = j_copy && (op == OP_RECT) && j_srcv;
    wire need_rs = j_copy && (op == OP_RECT) && !j_srcv;
    wire need_d  = j_copy && (op == OP_RECT) && j_t4;
    wire [1:0] n_rd = {1'b0, need_vs} + {1'b0, need_d};
    // Issue a byte when there is room for its entry and its reads
    wire issue = ENABLE && filling && (en_cnt < 4'd8) && (rq_cnt + {2'd0, n_rd} <= 4'd8) &&
                 (an_cnt + {3'd0, n_rd} <= 5'd16);
    wire rs_ask = issue & need_rs;
    // SPANS: ask for the row's four table bytes, one a clock
    wire sp_ask  = ENABLE && run && (op == OP_SPANS) && sp_read && (sp_n < 3'd4);
    assign ram_en   = rs_ask | sp_ask;
    assign ram_addr = sp_ask ? s[23:8] + {6'd0, sp_n[1:0], 8'd0} : s[23:8];

    // The entry at the front: all in? then finish it (and write it, unless see-through)
    wire       head_ok  = (en_cnt != 4'd0) && !en_ws[en_rp] && !en_wd[en_rp] && !(ram_on && ram_idx == en_rp);
    wire [2:0] how      = en_how[en_rp];
    wire [7:0] sb_raw   = en_sb[en_rp];
    wire [7:0] sb       = how[2] ? {sb_raw[3:0], sb_raw[7:4]} : sb_raw;
    wire [7:0] key      = en_key[en_rp];
    wire       t_hi     = how[1] && (sb[7:4] == key[3:0]);
    wire       t_lo     = how[1] && (sb[3:0] == key[3:0]);
    wire [7:0] out_b    = {t_hi ? en_db[en_rp][7:4] : sb[7:4], t_lo ? en_db[en_rp][3:0] : sb[3:0]};
    wire       see_thru = (how[0] && sb == key) || (t_hi && t_lo);
    wire       finish   = head_ok && (see_thru || wq_cnt < 3'd4);
    wire       wq_push  = finish && !see_thru;

    // Video memory: writes first (they free the pipeline), then reads
    wire       v_wr  = (wq_cnt != 3'd0);
    assign vreq  = ENABLE && (v_wr || rq_cnt != 4'd0);
    assign vwe   = v_wr;
    assign vaddr = v_wr ? wq[wq_rp][24:8] : rq_a[rq_rp];
    assign vdata = wq[wq_rp][7:0];
    wire       wq_pop = vgrant && v_wr;
    wire       rq_pop = vgrant && !v_wr;

    // LINE: this pixel's error, and whether the line steps sideways after it
    wire [15:0] e_sub  = e - j_emin;
    wire        e_side = e_sub[15];                          // (signed: below 0)
    // SPANS: the row's ends, once its four bytes are in
    wire [15:0] sp_left  = {sp_b[1], sp_b[0]};
    wire [15:0] sp_right = {sp_b[3], sp_b[2]};
    wire [15:0] sp_w1    = sp_right - sp_left;               // width - 1
    wire        sp_empty = sp_w1[15];                        // right < left: nothing on this row

    // Starting: a job that reads video memory waits for every earlier write
    wire job_ok    = (r_width != 16'd0) && ((r_height != 16'd0) || (r_mode[3:2] == OP_LINE));
    wire job_reads = r_mode[0] && (r_mode[3:2] == OP_RECT) && (r_mode[4] || r_mode[5]);
    wire can_start = !run && (!job_reads || drained);
    wire start     = ENABLE && (go | pend) && job_ok && can_start;
    wire [24:0] sstep_x = {{1{r_sstep[23]}}, r_sstep};
    wire [8:0]  racc_n  = {1'b0, racc} + {1'b0, j_srfrac};  // the rows' fraction, the next row ...
    wire        racc_c  = racc_n[8];                        // ... past a whole row: one more
    wire [24:0] srow_x  = {{1{r_srow[23]}}, r_srow};

    integer k;
    always @(posedge clk) begin
        if (start)          pend <= 1'b0;
        else if (go && job_ok) pend <= 1'b1;

        // ---- the entries: a new one at issue, data arriving, the front one finished
        if (issue) begin
            en_dst[en_wp] <= d;
            en_sb[en_wp]  <= j_value;           // (a fill's value; a copy's byte replaces it)
            en_key[en_wp] <= j_value;
            en_ws[en_wp]  <= need_vs | need_rs;
            en_wd[en_wp]  <= need_d;
            en_how[en_wp] <= (j_copy && op == OP_RECT) ? {j_sw4, j_t4, j_trans} : 3'b000;
            en_wp <= en_wp + 3'd1;
        end
        ram_on <= rs_ask;
        if (rs_ask) ram_idx <= en_wp;
        if (ram_on) begin
            en_sb[ram_idx] <= ram_data;
            en_ws[ram_idx] <= 1'b0;
        end
        if (vrvalid) begin
            if (an_t[an_rp][3]) begin
                en_db[an_t[an_rp][2:0]] <= vrdata;
                en_wd[an_t[an_rp][2:0]] <= 1'b0;
            end else begin
                en_sb[an_t[an_rp][2:0]] <= vrdata;
                en_ws[an_t[an_rp][2:0]] <= 1'b0;
            end
            an_rp <= an_rp + 4'd1;
        end
        if (finish) en_rp <= en_rp + 3'd1;
        en_cnt <= en_cnt + {3'd0, issue} - {3'd0, finish};

        // ---- reads to ask (source first, then destination) and the answers due
        if (issue && need_vs && need_d) begin
            rq_a[rq_wp]        <= s[24:8];
            rq_a[rq_wp + 3'd1] <= d;
            an_t[an_wp]        <= {1'b0, en_wp};
            an_t[an_wp + 4'd1] <= {1'b1, en_wp};
        end else if (issue && (need_vs || need_d)) begin
            rq_a[rq_wp]  <= need_vs ? s[24:8] : d;
            an_t[an_wp]  <= {need_d && !need_vs, en_wp};
        end
        if (issue) begin
            rq_wp <= rq_wp + {1'b0, n_rd};
            an_wp <= an_wp + {2'd0, n_rd};
        end
        if (rq_pop) rq_rp <= rq_rp + 3'd1;
        rq_cnt <= rq_cnt + {2'd0, issue ? n_rd : 2'd0} - {3'd0, rq_pop};
        an_cnt <= an_cnt + {3'd0, issue ? n_rd : 2'd0} - {4'd0, vrvalid};

        // ---- writes
        if (wq_push) begin
            wq[wq_wp] <= {en_dst[en_rp], out_b};
            wq_wp     <= wq_wp + 2'd1;
        end
        if (wq_pop) wq_rp <= wq_rp + 2'd1;
        wq_cnt <= wq_cnt + {2'd0, wq_push} - {2'd0, wq_pop};

        // ---- SPANS: the row's table bytes
        sp_rd_on <= sp_ask;
        sp_rd_i  <= sp_n[1:0];
        if (sp_ask) sp_n <= sp_n + 3'd1;
        if (sp_rd_on) begin
            sp_b[sp_rd_i] <= ram_data;
            sp_got <= sp_got + 3'd1;
        end

        // ---- walking the job
        if (start) begin
            run     <= 1'b1;
            op      <= r_mode[3:2];
            d       <= r_dst;    d_row <= r_dst;
            s       <= {r_srcb, r_src};  s_row <= {r_srcb, r_src};
            x_left  <= r_width;  y_left <= (r_mode[3:2] == OP_LINE) ? 16'd1 : r_height;
            j_dstep <= r_dstep;  j_drow <= r_drow;  j_width <= r_width;
            j_sstep <= sstep_x;  j_srow <= srow_x;
            j_value <= r_value;  j_copy <= r_mode[0];  j_trans <= r_mode[1];
            j_srcv  <= r_mode[4];  j_t4 <= r_mode[5];  j_sw4 <= r_mode[6];
            e       <= r_err;    j_emin <= r_emin;  j_emaj <= r_emaj;
            j_srfrac <= r_srfrac;  j_srstride <= r_srstride;  racc <= 8'd0;
            sp_read <= 1'b1;     sp_n <= 3'd0;      sp_got <= 3'd0;
        end else if (run && op == OP_SPANS && sp_read) begin
            // the row's four bytes are in: its run, or (nothing on it) the next row
            if (sp_got == 3'd4 && !sp_rd_on) begin
                if (!sp_empty) begin
                    sp_read <= 1'b0;
                    d       <= d_row + {1'b0, sp_left};
                    x_left  <= sp_w1 + 16'd1;
                end else if (y_left != 16'd1) begin
                    y_left  <= y_left - 16'd1;
                    d_row   <= d_row + {{1{j_drow[15]}}, j_drow};
                    s       <= s + 25'h000100;
                    sp_n    <= 3'd0;  sp_got <= 3'd0;
                end else begin
                    run <= 1'b0;
                end
            end
        end else if (issue) begin
            if (x_left != 16'd1) begin                  // along the row (or the line)
                x_left <= x_left - 16'd1;
                if (op == OP_LINE) begin
                    e <= e_side ? e_sub + j_emaj : e_sub;
                    d <= d + {{1{j_dstep[15]}}, j_dstep} + (e_side ? {{1{j_drow[15]}}, j_drow} : 17'd0);
                end else begin
                    d <= d + {{1{j_dstep[15]}}, j_dstep};
                    if (op == OP_RECT) s <= s + j_sstep;   // (SPANS: s is the table row, not stepped here)
                end
            end else if (y_left != 16'd1) begin         // the next row
                y_left <= y_left - 16'd1;
                if (op == OP_SPANS) begin
                    d_row   <= d_row + {{1{j_drow[15]}}, j_drow};
                    s       <= s + 25'h000100;
                    sp_read <= 1'b1;  sp_n <= 3'd0;  sp_got <= 3'd0;
                end else begin
                    x_left <= j_width;
                    d      <= d_row + {{1{j_drow[15]}}, j_drow};
                    d_row  <= d_row + {{1{j_drow[15]}}, j_drow};
                    s      <= s_row + j_srow + (racc_c ? {9'd0, j_srstride, 8'd0} : 25'd0);
                    s_row  <= s_row + j_srow + (racc_c ? {9'd0, j_srstride, 8'd0} : 25'd0);
                    racc   <= racc_n[7:0];
                end
            end else begin
                run <= 1'b0;                            // the last byte is issued
            end
        end

        if (reset) begin
            run <= 1'b0; pend <= 1'b0; ram_on <= 1'b0; sp_rd_on <= 1'b0;
            en_wp <= 3'd0; en_rp <= 3'd0; en_cnt <= 4'd0;
            rq_wp <= 3'd0; rq_rp <= 3'd0; rq_cnt <= 4'd0;
            an_wp <= 4'd0; an_rp <= 4'd0; an_cnt <= 5'd0;
            wq_wp <= 2'd0; wq_rp <= 2'd0; wq_cnt <= 3'd0;
            for (k = 0; k < 8; k = k + 1) begin en_ws[k] <= 1'b0; en_wd[k] <= 1'b0; end
        end
    end
    assign hold = pend;

    // ---- Reading the registers (registered, like every chip's) ------------------
    always @(posedge clk) begin
        if (en) case (addr)
            5'd0:  dout <= r_dst[7:0];
            5'd1:  dout <= r_dst[15:8];
            5'd2:  dout <= {7'd0, r_dst[16]};
            5'd3:  dout <= r_dstep[7:0];
            5'd4:  dout <= r_dstep[15:8];
            5'd5:  dout <= r_drow[7:0];
            5'd6:  dout <= r_drow[15:8];
            5'd7:  dout <= r_src[7:0];
            5'd8:  dout <= r_src[15:8];
            5'd9:  dout <= r_src[23:16];
            5'd10: dout <= r_sstep[7:0];
            5'd11: dout <= r_sstep[15:8];
            5'd12: dout <= r_sstep[23:16];
            5'd13: dout <= r_srow[7:0];
            5'd14: dout <= r_srow[15:8];
            5'd15: dout <= r_srow[23:16];
            5'd16: dout <= r_width[7:0];
            5'd17: dout <= r_width[15:8];
            5'd18: dout <= r_height[7:0];
            5'd19: dout <= r_height[15:8];
            5'd20: dout <= r_value;
            5'd21: dout <= {1'b0, r_mode};
            5'd22: dout <= {busy, pend, 6'd0};
            5'd23: dout <= r_err[7:0];
            5'd24: dout <= r_err[15:8];
            5'd25: dout <= r_emin[7:0];
            5'd26: dout <= r_emin[15:8];
            5'd27: dout <= r_emaj[7:0];
            5'd28: dout <= r_emaj[15:8];
            5'd29: dout <= {7'd0, r_srcb};
            5'd30: dout <= r_srfrac;
            5'd31: dout <= r_srstride;
            default: dout <= 8'd0;
        endcase
    end

endmodule

`default_nettype wire

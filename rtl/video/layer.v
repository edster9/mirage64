// ============================================================================
// Mirage 64 — layer.v: one layer of the picture (the video chip has two)
// ============================================================================
// A layer draws ONE LINE AHEAD: while the monitor's beam draws line y, the
// layer works out line y+1, pixel by pixel, into its line buffer: one byte per
// pixel, a palette index (0 = transparent). The picture side only reads
// buffers and picks the front layer's pixel unless it is 0 (video.v). This is
// how VERA (Commander X16) works, and it makes everything else simple: smooth
// scrolling, doubled pixels, any mix of modes.
//
// Modes (CONFIG bits 1..0):
//   off
//   TEXT    the map holds (character, colors): 8x16 cells drawn with the font
//           (inside the chip), low nibble foreground, high nibble background.
//           The text screen BASIC uses: layer 1 at power-on.
//   TILES   the map holds 2-byte entries: tile number (10 bits), flips,
//           palette offset. A tile is 8 or 16 pixels square, 1, 2, 4 or 8
//           bits per pixel, stored in video memory at TILEBASE.
//   BITMAP  every pixel stored, a row after the other, from TILEBASE:
//           320 or 640 wide, 1, 2, 4 or 8 bits per pixel.
//
// CONFIG: bits 3..2 depth (0: 1 bit per pixel, 1: 2, 2: 4, 3: 8),
//         bit 4 HSCALE (pixels twice as wide: 320 across), bit 5 VSCALE (twice
//         as tall: 240 lines), bit 6 tiles 16 wide, bit 7 tiles 16 tall.
// Map entry (tiles, like VERA): byte 0 tile number bits 7..0; byte 1 bits 1..0
//   tile number bits 9..8, bit 2 flip sideways, bit 3 flip upside down, bits
//   7..4 palette offset (2/4-bit pixels: color = offset * 16 + pixel).
//
// How a line is made, in GROUPS of 8 pixels. Video memory answers LATE (any
// number of clocks after a request, in order: vram.v), so fetching is split in
// two, and both run ahead of the pixels:
//   MAP    (tiles, text) asks for the map entries, a few tiles ahead, into a
//          small queue.
//   DATA   takes the next map entry and asks for the group's bytes (the tile's
//          bytes for this row; or the bitmap's bytes; TEXT: one font byte,
//          from inside the chip). Up to 4 groups can be on their way at once.
//   EMIT   turns the oldest complete group into 8 palette indices, one per
//          clock, into the line buffer.
// Every request to video memory gets a TAG in a little queue ("map byte low",
// "data byte k of group slot s"); answers come back in the same order, so the
// tag at the front of the queue says where each arriving byte belongs.
// Video memory is shared (the CPU's ports, the other layer, the sprites): a
// layer only gets the turns nobody else uses. A line has 800 clocks; see
// lesson 10b for what fits.
//
// DOUBLED LINES (VSCALE, 240 lines): screen lines 2k and 2k+1 show the same
// line of the layer. When nothing changed in between (every setting the same,
// line 2k finished), line 2k+1 isn't made again: the picture simply shows
// line 2k's buffer once more. Half the video memory traffic in 240-line modes
// (on the board, video memory is the SDRAM, shared and not instant). So the
// layer, not the beam, says which buffer is shown (show_buf).
// ============================================================================

`default_nettype none

module layer #(
    parameter ENABLE = 1                // 0: always off (build profiles, system_top.v)
) (
    input  wire        clk,
    input  wire        reset,

    // Configuration (the registers are in video.v)
    input  wire [7:0]  config_r,     // CONFIG (see above)
    input  wire [3:0]  mapsize,      // bits 1..0: map width 32/64/128/256 tiles; bits 3..2: height
    input  wire [7:0]  mapbase,      // the map at video address MAPBASE * 512
    input  wire [7:0]  tilebase,     // tiles / the bitmap at TILEBASE * 512
    input  wire [9:0]  hscroll,      // (tiles, text) the map pixel shown at the left edge
    input  wire [9:0]  vscroll,      // ... and at the top
    input  wire [3:0]  bmp_pal,      // (bitmap, 1/2/4 bits per pixel) palette offset

    // The text cursor (TEXT mode): a cell drawn with its colors swapped
    input  wire        cursor_on,    // shown this frame (on, and not in a blink's off phase)
    input  wire [6:0]  cur_x,
    input  wire [4:0]  cur_y,
    input  wire        cur_under,    // underline: only the cell's last 2 pixel rows

    // When: make screen line `line` (0..479), to be shown next; and show_go: the
    // beam starts a visible line (show the line made for it)
    input  wire        start,
    input  wire [8:0]  line,
    input  wire        show_go,
    output wire        show_buf,     // which of the two line buffers the picture reads now
    output wire        late,         // a pulse: the last line wasn't finished in time

    // Video memory (through the arbiter in video.v)
    output wire        vreq,
    output wire [16:0] vaddr,
    input  wire        vgrant,       // our request was taken on this clock
    input  wire        vvalid,       // a byte of ours arrives (vdata), oldest request first
    input  wire [7:0]  vdata,

    // The font (TEXT mode; inside the chip, shared with the other layer)
    output wire        freq,
    output wire [11:0] faddr,
    input  wire        fgrant,       // granted: the byte comes on the next clock
    input  wire [7:0]  fdata,

    // The picture reads the line buffer: {buffer, pixel}
    input  wire [10:0] rd_addr,
    output reg  [7:0]  rd_q
);

    localparam [1:0] M_OFF = 2'd0, M_TEXT = 2'd1, M_TILE = 2'd2, M_BMP = 2'd3;
    // The data fetcher's steps
    localparam [1:0] B_SETUP = 2'd0, B_ISSUE = 2'd1, B_FONT = 2'd2, B_IDLE = 2'd3;
    // Tag kinds
    localparam [1:0] T_MAPLO = 2'd0, T_MAPHI = 2'd1, T_DATA = 2'd2;

    // ---- The line buffer: two lines of 640 pixels (one made, one shown) ------
    reg        prep_buf;         // the buffer of the line made last (shown at the next show_go)
    reg        disp_q;           // the buffer shown now
    assign show_buf = show_go ? prep_buf : disp_q;
    reg [7:0] lb [0:2047];
    always @(posedge clk) if (ENABLE && config_r[1:0] != M_OFF) rd_q <= lb[rd_addr];   // (an off layer rests)

    // ---- This line's settings (taken at `start`) -----------------------------
    reg [1:0]  l_mode, l_depth;
    reg        l_tw16, l_th16, l_buf, l_hscale;
    reg [3:0]  l_trow;           // the pixel row inside the tiles (0..15)
    reg [4:0]  l_srow;           // TEXT: the screen row (for the cursor)
    reg [16:0] l_rowaddr;        // the map row's address (tiles, text)
    reg [7:0]  l_colmask;        // map width - 1
    reg [3:0]  l_trow_max;       // 7 or 15
    reg        l_on;             // this line is still being made
    reg [9:0]  px;               // the next pixel to write
    reg [6:0]  text_col;         // TEXT: the cell being emitted (its screen column)

    wire [3:0] nbytes = 4'd1 << l_depth;               // bytes per 8 pixels: 1, 2, 4, 8

    // ---- The tags of our requests on their way (answers come back in order) ---
    // tag = {kind[1:0], slot[1:0], k[2:0]}
    reg [6:0]  tq [0:7];
    reg [2:0]  tq_wp, tq_rp;
    reg [3:0]  tq_cnt;            // requests on their way (ours, including a line's leftovers)
    reg [3:0]  drop;              // answers still due from an earlier line: thrown away
    wire       tq_space = (tq_cnt < 4'd8);
    wire [6:0] tq_head = tq[tq_rp];

    // ---- MAP: the map entries, fetched ahead --------------------------------
    reg [15:0] mq [0:3];          // {byte 1, byte 0}
    reg [1:0]  mq_wp, mq_rp;      // where the next arriving entry goes / the oldest
    reg [2:0]  mq_full;           // entries complete
    reg [2:0]  mq_used;           // entries asked for or complete (not yet used up)
    reg [7:0]  a_left;            // map entries still to ask for on this line
    reg        a_hi;              // the next byte to ask for is the entry's high byte
    reg [7:0]  a_col;             // the map column being asked for
    reg [16:0] a_addr;            // its address (low byte)
    wire       a_want = (a_left != 8'd0) && (a_hi || mq_used < 3'd4);

    // ---- DATA: groups on their way (4 slots) -----------------------------------
    reg [63:0] g_data [0:3];      // the pixel bytes, the leftmost in bits 63..56
    reg [7:0]  g_col  [0:3];      // TEXT: colors; else: palette offset in bits 7..4
    reg        g_flip [0:3];      // TILES: flipped sideways
    reg [3:0]  g_got  [0:3];      // bytes arrived
    reg [1:0]  g_wp, g_rp;        // the slot being asked for / the oldest
    reg [2:0]  g_used;            // slots in use
    reg [1:0]  b_step;
    reg [2:0]  b_k;               // which data byte is next
    reg [7:0]  b_left;            // groups still to ask for
    reg        b_half;            // 16-wide tiles: the right half
    reg [16:0] b_addr;            // this group's first byte
    reg [16:0] bmp_addr;          // BITMAP: the next group's first byte
    reg [1:0]  f_slot;            // TEXT: the group a font byte is for
    reg        f_pend;            // a font byte arrives this clock

    wire [15:0] mq_head = mq[mq_rp];
    wire        b_issue = (b_step == B_ISSUE) && tq_space;
    wire        a_ask   = !b_issue && a_want && tq_space;
    assign vreq  = ENABLE && l_on && (b_issue || a_ask);
    assign vaddr = b_issue ? (b_addr + {14'd0, b_k}) : (a_addr | {16'd0, a_hi});
    assign freq  = ENABLE && l_on && (b_step == B_FONT);
    assign faddr = {mq_head[7:0], l_trow};

    // ---- This clock's events (each counter below changes in one place) ---------
    wire       ret_live  = vvalid && (drop == 4'd0);
    wire       ret_maphi = ret_live && (tq_head[6:5] == T_MAPHI);
    wire       a_grant   = vgrant && !b_issue;            // a map byte was asked for
    wire       a_lo      = a_grant && !a_hi;              // ... the first of an entry: reserve its place
    wire       d_grant   = vgrant && b_issue;             // a data byte was asked for
    wire       b_take    = (b_step == B_SETUP) && l_on && (g_used < 3'd4) &&
                           ((l_mode == M_BMP) || (mq_full != 3'd0));
    wire       b_end     = (d_grant && ({1'b0, b_k} == nbytes - 4'd1)) || fgrant;   // the group is asked for
    wire       b_pop     = b_end && (l_mode != M_BMP) && !(l_tw16 && !b_half);   // its map entry is used up

    // ---- Emitting a group -----------------------------------------------------
    reg        e_on;
    reg [3:0]  e_cnt;            // pixels left in the group
    reg [2:0]  e_skip;           // pixels to skip (fine scrolling: the first group only)
    reg [63:0] e_data;
    reg [7:0]  e_col;            // TEXT: colors; else: palette offset in bits 7..4
    reg        e_inv;            // TEXT: the cursor swaps the colors here

    // A group's 8 pixels, flipped sideways (pixel 0 <-> 7) for tiles with hflip
    function [63:0] flip_px(input [63:0] d, input [1:0] dep);
        integer i;
        begin
            flip_px = 64'd0;
            case (dep)
                2'd0: for (i = 0; i < 8; i = i + 1) flip_px[63 - i]           = d[56 + i];
                2'd1: for (i = 0; i < 8; i = i + 1) flip_px[63 - 2*i -: 2]    = d[49 + 2*i -: 2];
                2'd2: for (i = 0; i < 8; i = i + 1) flip_px[63 - 4*i -: 4]    = d[35 + 4*i -: 4];
                default: for (i = 0; i < 8; i = i + 1) flip_px[63 - 8*i -: 8] = d[7 + 8*i -: 8];
            endcase
        end
    endfunction

    // The pixel at the front of the group -> its palette index (0 = transparent)
    function [7:0] pixel_idx(input [7:0] v8, input [7:0] colors, input inv, input [1:0] mode, input [1:0] dep);
        if (mode == M_TEXT)
            pixel_idx = (v8[7] ^ inv) ? {4'd0, colors[3:0]} : {4'd0, colors[7:4]};
        else case (dep)
            2'd0: pixel_idx = v8[7] ? {colors[7:4], 4'd1} : 8'd0;
            2'd1: pixel_idx = (v8[7:6] != 2'd0) ? {colors[7:4], 2'd0, v8[7:6]} : 8'd0;
            2'd2: pixel_idx = (v8[7:4] != 4'd0) ? {colors[7:4], v8[7:4]} : 8'd0;
            default: pixel_idx = v8;
        endcase
    endfunction

    wire [9:0] last_px   = l_hscale ? 10'd319 : 10'd639;
    wire [3:0] g_need    = (l_mode == M_TEXT) ? 4'd1 : nbytes;
    wire       g_ready   = (g_used != 3'd0) && (g_got[g_rp] == g_need);
    wire       load      = l_on && g_ready && (!e_on || e_cnt == 4'd1);
    wire       cursor_at = (l_mode == M_TEXT) && cursor_on && (text_col == cur_x) && (l_srow == cur_y) &&
                           (!cur_under || l_trow >= 4'd14);

    // (Temporaries "=" below: worked out only on the clocks that use them.)
    reg [8:0]  sy;
    reg [11:0] src_y;
    reg [3:0]  mw_log, h_log;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [12:0] h_size;           // (bit 12: a 4096-pixel map, masked by all 12 bits)
    /* verilator lint_on UNUSEDSIGNAL */
    reg [16:0] bmp_row;
    reg        th16, tw16_v;
    reg [2:0]  rb_log, tb_log;
    reg [9:0]  idx10;
    reg [3:0]  trow_v;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [26:0] tile_off;         // (bits above 16 wrap away)
    /* verilator lint_on UNUSEDSIGNAL */
    reg [7:0]  next_col, col_v, groups_v;
    reg [16:0] rowaddr_v;
    reg        hflip_v, half_eff;
    reg        nb_v;
    reg        a_done_v;

    // Only on clocks where something can change (speed pass): a byte arriving or
    // asked for, a line being made, a new line, a reset. On the other clocks (an
    // off layer; a layer that has finished its line) every register keeps its
    // value, so skipping the block is the same hardware: the simulation just
    // doesn't walk through it. (It works because Verilator keeps the block in one
    // piece: -fno-split, see the Makefile.)
    // Doubled lines: what the last line was made with
    reg  [7:0] s_cfg, s_mb, s_tb;
    reg  [3:0] s_ms, s_bp;
    reg  [9:0] s_hs, s_vs;
    reg  [6:0] s_cx;
    reg  [4:0] s_cy;
    reg  [1:0] s_cur;
    reg  [8:0] s_line;
    reg        s_valid;
    wire same_as_last = s_valid && (line == s_line + 9'd1) && (config_r == s_cfg) && (mapsize == s_ms) &&
                        (mapbase == s_mb) && (tilebase == s_tb) && (hscroll == s_hs) && (vscroll == s_vs) &&
                        (bmp_pal == s_bp) && (cur_x == s_cx) && (cur_y == s_cy) && ({cursor_on, cur_under} == s_cur);
    // the second of a doubled line, the first finished, nothing changed: show it again
    wire reuse = start && config_r[5] && line[0] && (config_r[1:0] != M_OFF) && !l_on && same_as_last;
    assign late  = start && l_on;

    wire active_now = vvalid | f_pend | vgrant | fgrant | e_on | l_on | start | show_go | reset;
    always @(posedge clk) if (ENABLE && active_now) begin
        // ---- A byte arrives: the oldest tag says where it goes ------------------
        if (vvalid) begin
            tq_rp <= tq_rp + 3'd1;
            if (drop != 4'd0) drop <= drop - 4'd1;       // a leftover from an earlier line
        end
        if (ret_live) begin
            case (tq_head[6:5])
                T_MAPLO: mq[mq_wp][7:0] <= vdata;
                T_MAPHI: begin
                    mq[mq_wp][15:8] <= vdata;
                    mq_wp <= mq_wp + 2'd1;
                end
                default: begin
                    g_data[tq_head[4:3]][63 - 8 * tq_head[2:0] -: 8] <= vdata;
                    g_got[tq_head[4:3]] <= g_got[tq_head[4:3]] + 4'd1;
                end
            endcase
        end
        if (f_pend) begin
            g_data[f_slot][63:56] <= fdata;
            g_got[f_slot] <= 4'd1;
        end
        f_pend <= fgrant;

        // ---- MAP: an entry's byte was asked for --------------------------------
        if (a_grant) begin
            tq[tq_wp] <= {a_hi ? T_MAPHI : T_MAPLO, 2'd0, 3'd0};
            if (!a_hi) begin
                a_hi <= 1'b1;
            end else begin
                a_hi     <= 1'b0;
                a_left   <= a_left - 8'd1;
                next_col = (a_col + 8'd1) & l_colmask;
                a_col    <= next_col;
                a_addr   <= l_rowaddr + {8'd0, next_col, 1'b0};
            end
        end

        // ---- DATA: a group's slot, its bytes, the next group ---------------------
        if (d_grant) begin
            tq[tq_wp] <= {T_DATA, g_wp, b_k};
            b_k <= b_k + 3'd1;
        end
        if (fgrant) f_slot <= g_wp;
        if (b_take) begin
            // the group's slot: its colors / palette offset, and its first byte's address
            g_got[g_wp] <= 4'd0;
            b_k <= 3'd0;
            if (l_mode == M_BMP) begin
                g_col[g_wp]  <= {bmp_pal, 4'd0};
                g_flip[g_wp] <= 1'b0;
                b_addr   <= bmp_addr;
                bmp_addr <= bmp_addr + {13'd0, nbytes};
                b_step   <= B_ISSUE;
            end else begin
                g_col[g_wp]  <= mq_head[15:8];
                hflip_v       = mq_head[10] & (l_mode == M_TILE);
                g_flip[g_wp] <= hflip_v;
                if (l_mode == M_TEXT) begin
                    b_step <= B_FONT;
                end else begin
                    // the tile's bytes for this row: TILEBASE + number x tile size + row x row size
                    idx10    = mq_head[9:0];
                    trow_v   = mq_head[11] ? (l_trow_max - l_trow) : l_trow;
                    rb_log   = {1'b0, l_depth} + {2'b0, l_tw16};
                    tb_log   = rb_log + (l_th16 ? 3'd4 : 3'd3);
                    tile_off = {17'd0, idx10} << tb_log;
                    half_eff = l_tw16 & (b_half ^ hflip_v);
                    b_addr   <= {tilebase, 9'd0} + tile_off[16:0] + ({13'd0, trow_v} << rb_log) +
                                (half_eff ? {13'd0, nbytes} : 17'd0);
                    b_step   <= B_ISSUE;
                end
            end
        end
        if (b_end) begin
            g_wp   <= g_wp + 2'd1;
            b_left <= b_left - 8'd1;
            b_step <= (b_left == 8'd1) ? B_IDLE : B_SETUP;
            if (l_mode != M_BMP && l_tw16) b_half <= !b_half;    // 16-wide tiles: left half, right half
            if (b_pop) mq_rp <= mq_rp + 2'd1;
        end

        // ---- The counters ------------------------------------------------------
        if (vgrant) tq_wp <= tq_wp + 3'd1;
        tq_cnt  <= tq_cnt  + {3'd0, vgrant} - {3'd0, vvalid};
        mq_used <= mq_used + {2'd0, a_lo}      - {2'd0, b_pop};
        mq_full <= mq_full + {2'd0, ret_maphi} - {2'd0, b_pop};
        g_used  <= g_used  + {2'd0, b_take}    - {2'd0, load};

        // ---- Emit one pixel -------------------------------------------------
        if (e_on) begin
            if (e_skip != 3'd0) begin
                e_skip <= e_skip - 3'd1;
            end else begin
                lb[{l_buf, px}] <= pixel_idx(e_data[63:56], e_col, e_inv, l_mode, l_depth);
                px <= px + 10'd1;
                if (px == last_px) l_on <= 1'b0;       // the line is complete
            end
            case (l_mode == M_TEXT ? 2'd0 : l_depth)
                2'd0: e_data <= {e_data[62:0], 1'b0};
                2'd1: e_data <= {e_data[61:0], 2'b0};
                2'd2: e_data <= {e_data[59:0], 4'b0};
                default: e_data <= {e_data[55:0], 8'b0};
            endcase
            e_cnt <= e_cnt - 4'd1;
            if (e_cnt == 4'd1 || (e_skip == 3'd0 && px == last_px)) e_on <= 1'b0;
        end

        // ---- The oldest complete group -> the emitter -----------------------------
        if (load) begin
            e_data <= g_flip[g_rp] ? flip_px(g_data[g_rp], l_depth) : g_data[g_rp];
            e_col  <= g_col[g_rp];
            e_inv  <= cursor_at;
            e_cnt  <= 4'd8;
            e_on   <= 1'b1;
            text_col <= text_col + 7'd1;
            g_rp   <= g_rp + 2'd1;
        end

        // ---- The beam starts a visible line: show the line made for it ----------
        if (show_go) disp_q <= prep_buf;

        // ---- A new line --------------------------------------------------------
        if (start) begin
            sy     = vscale_line(line, config_r[5]);
            th16   = config_r[7] | (config_r[1:0] == M_TEXT);
            tw16_v = config_r[6] & (config_r[1:0] == M_TILE);
            mw_log = 4'd5 + {2'd0, mapsize[1:0]};
            h_log  = 4'd5 + {2'd0, mapsize[3:2]} + (th16 ? 4'd4 : 4'd3);   // log2(map height in pixels)
            h_size = 13'd1 << h_log;
            l_mode    <= config_r[1:0];
            l_depth   <= config_r[3:2];
            l_hscale  <= config_r[4];
            l_tw16    <= tw16_v;
            l_th16    <= th16;
            l_trow_max <= th16 ? 4'd15 : 4'd7;
            // which buffer: a new line goes into the one NOT shown next; a reused
            // line is the one shown next, once more
            nb_v = show_go ? prep_buf : disp_q;
            prep_buf  <= reuse ? nb_v : ~nb_v;
            l_buf     <= ~nb_v;
            s_cfg <= config_r; s_ms <= mapsize; s_mb <= mapbase; s_tb <= tilebase; s_hs <= hscroll;
            s_vs <= vscroll; s_bp <= bmp_pal; s_cx <= cur_x; s_cy <= cur_y; s_cur <= {cursor_on, cur_under};
            s_line <= line; s_valid <= 1'b1;
            l_srow    <= sy[8:4];
            l_colmask <= (8'd32 << mapsize[1:0]) - 8'd1;
            // the map row and the pixel row inside it (the map wraps around)
            src_y = ({3'd0, sy} + {2'd0, vscroll}) & (h_size[11:0] - 12'd1);   // (4096: all 12 bits)
            if (th16) begin
                l_trow   <= src_y[3:0];
                rowaddr_v = {mapbase, 9'd0} + ({9'd0, src_y[11:4]} << (mw_log + 4'd1));
            end else begin
                l_trow   <= {1'b0, src_y[2:0]};
                rowaddr_v = {mapbase, 9'd0} + ({9'd0, src_y[10:3]} << (mw_log + 4'd1));
            end
            if (tw16_v) begin
                col_v = {2'd0, hscroll[9:4]} & ((8'd32 << mapsize[1:0]) - 8'd1);
                b_half <= hscroll[3];
            end else begin
                col_v = {1'd0, hscroll[9:3]} & ((8'd32 << mapsize[1:0]) - 8'd1);
                b_half <= 1'b0;
            end
            l_rowaddr <= rowaddr_v;
            a_col     <= col_v;
            a_addr    <= rowaddr_v + {8'd0, col_v, 1'b0};
            a_hi      <= 1'b0;
            // groups on this line, and the map entries they need
            groups_v = (config_r[4] ? 8'd40 : 8'd80) +
                       ((config_r[1:0] != M_BMP && hscroll[2:0] != 3'd0) ? 8'd1 : 8'd0);
            b_left <= groups_v;
            a_done_v = (config_r[1:0] == M_BMP) || (config_r[1:0] == M_OFF);
            a_left <= (a_done_v || reuse) ? 8'd0 :
                      tw16_v ? ((groups_v + {7'd0, hscroll[3]} + 8'd1) >> 1) : groups_v;
            // a bitmap: its line starts at TILEBASE + line x (bytes per line: 40 or 80, x bits per pixel)
            bmp_row  = ({8'd0, sy} << 2) + {8'd0, sy};                       // sy x 5 ...
            bmp_addr <= {tilebase, 9'd0} + (bmp_row << (4'd3 + {3'd0, ~config_r[4]} + {2'd0, config_r[3:2]}));
            e_skip   <= (config_r[1:0] == M_BMP) ? 3'd0 : hscroll[2:0];
            l_on     <= (config_r[1:0] != M_OFF) && !reuse;
            b_step   <= (config_r[1:0] == M_OFF || reuse) ? B_IDLE : B_SETUP;
            // whatever is still on its way belongs to the old line: drop it (the
            // answers still come, in order, and still pop their tags)
            drop     <= tq_cnt + {3'd0, vgrant} - {3'd0, vvalid};
            mq_wp    <= 2'd0;
            mq_rp    <= 2'd0;
            mq_full  <= 3'd0;
            mq_used  <= 3'd0;
            g_wp     <= 2'd0;
            g_rp     <= 2'd0;
            g_used   <= 3'd0;
            f_pend   <= 1'b0;
            e_on     <= 1'b0;
            px       <= 10'd0;
            text_col <= 7'd0;
        end

        if (reset) begin
            l_on   <= 1'b0;
            e_on   <= 1'b0;
            f_pend <= 1'b0;
            b_step <= B_IDLE;
            a_left <= 8'd0;
            tq_wp  <= 3'd0;
            tq_rp  <= 3'd0;
            tq_cnt <= 4'd0;
            drop   <= 4'd0;
            l_mode <= M_OFF;
            s_valid <= 1'b0;
        end
    end

    function [8:0] vscale_line(input [8:0] y, input vs);
        vscale_line = vs ? {1'b0, y[8:1]} : y;
    endfunction

endmodule

`default_nettype wire

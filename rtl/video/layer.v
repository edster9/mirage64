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
// How a line is made, in groups of 8 pixels:
//   FETCH  ask video memory for the group's bytes (map entry, then the tile's
//          bytes for this row; or the bitmap's bytes), one request per clock.
//          A byte asked for on one clock arrives on the next (vram.v).
//   EMIT   turn the group into 8 palette indices, one per clock, into the line
//          buffer. While one group is emitted, the next is fetched.
// Video memory is shared (the CPU's ports, the other layer): a layer only gets
// the clocks nobody else uses. A line has 800 clocks; see lesson 10b for what fits.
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

    // When: draw screen line `line` (0..479) into buffer line[0]
    input  wire        start,
    input  wire [8:0]  line,

    // Video memory (through the arbiter in video.v)
    output wire        vreq,
    output wire [16:0] vaddr,
    input  wire        vgrant,       // our request is done this clock; the byte comes on the next
    input  wire [7:0]  vdata,

    // The font (TEXT mode; inside the chip, shared with the other layer)
    output wire        freq,
    output wire [11:0] faddr,
    input  wire        fgrant,
    input  wire [7:0]  fdata,

    // The picture reads the line buffer: {buffer, pixel}
    input  wire [10:0] rd_addr,
    output reg  [7:0]  rd_q
);

    localparam [1:0] M_OFF = 2'd0, M_TEXT = 2'd1, M_TILE = 2'd2, M_BMP = 2'd3;
    localparam [1:0] S_MAP0 = 2'd0, S_MAP1 = 2'd1, S_DATA = 2'd2, S_ASKED = 2'd3;

    // ---- The line buffer: two lines of 640 pixels (one drawn, one shown) -----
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
    reg [7:0]  col;              // the map column being fetched
    reg        half;             // 16-wide tiles: the right half
    reg [7:0]  groups_left;      // groups still to fetch
    reg [9:0]  px;               // the next pixel to write
    reg [6:0]  text_col;             // TEXT: the cell being loaded (its screen column)

    // ---- Fetching a group ---------------------------------------------------
    reg        f_on;             // still groups to fetch on this line
    reg [1:0]  f_step;           // what to ask for next (S_*)
    reg [2:0]  f_k;              // which data byte
    reg [7:0]  g_m0, g_m1;       // the map entry
    reg [63:0] g_data;           // the pixel bytes, the leftmost in bits 63..56
    reg [1:0]  g_gotm;           // map bytes arrived
    reg [3:0]  g_gotd;           // data bytes arrived
    reg        v_pend;           // a video memory byte arrives this clock ...
    reg [3:0]  v_slot;           // ... for: 0 map lo, 1 map hi, 8+k data byte k
    reg        f_pend;           // a font byte arrives this clock

    wire [3:0] nbytes   = 4'd1 << l_depth;               // bytes per 8 pixels: 1, 2, 4, 8
    wire       maps_in  = (g_gotm == 2'b11);
    wire       g_done   = (f_step == S_ASKED) && !v_pend && !f_pend &&
                          ((l_mode == M_BMP) || maps_in) &&
                          ((l_mode == M_TEXT) ? (g_gotd == 4'd1) : (g_gotd == nbytes));

    // Where the tile's bytes for this row are
    wire       hflip    = g_m1[2];
    wire       half_eff = l_tw16 & (half ^ hflip);
    // (Addresses are worked out in registers, once: the map entry's when the column
    // changes, the tile row's when the map entry arrives. As plain wires they would be
    // recalculated on every clock, which costs the simulation dearly: lesson 9.)
    reg  [16:0] map_addr;        // this column's map entry
    reg  [16:0] row_addr;        // TILES: the tile's bytes for this pixel row; BITMAP: the group's
    wire [16:0] data_addr = row_addr + ((l_mode == M_TILE && half_eff) ? {13'd0, nbytes} : 17'd0) + {14'd0, f_k};

    wire want_data = (f_step == S_DATA) && (l_mode != M_TEXT) && ((l_mode == M_BMP) || maps_in);
    assign vreq  = ENABLE && f_on && !g_done && ((f_step == S_MAP0) || (f_step == S_MAP1) || want_data);
    assign vaddr = (f_step == S_MAP0) ? map_addr : (f_step == S_MAP1) ? {map_addr[16:1], 1'b1} : data_addr;
    assign freq  = ENABLE && f_on && !g_done && (l_mode == M_TEXT) && (f_step == S_DATA) && g_gotm[0];
    assign faddr = {g_m0, l_trow};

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
    wire       load      = g_done && (!e_on || e_cnt == 4'd1);
    wire       cursor_at = (l_mode == M_TEXT) && cursor_on && (text_col == cur_x) && (l_srow == cur_y) &&
                           (!cur_under || l_trow >= 4'd14);

    // (Temporaries "=" below: worked out only on the clock that starts a line.)
    reg [8:0]  sy;
    reg [11:0] src_y;
    reg [3:0]  mw_log, h_log;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [12:0] h_size;           // (bit 12: a 4096-pixel map, masked by all 12 bits)
    /* verilator lint_on UNUSEDSIGNAL */
    reg [16:0] bmp_row;
    reg        th16;
    reg [2:0]  rb_log, tb_log;
    reg [9:0]  idx10;
    reg [3:0]  trow_v;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [26:0] tile_off;         // (bits above 16 wrap away)
    /* verilator lint_on UNUSEDSIGNAL */
    reg [7:0]  next_col, col_v;
    reg [16:0] rowaddr_v;

    // Only on clocks where something can change (speed pass): a byte arriving or
    // asked for, a group being fetched or emitted, a new line, a reset. On the
    // other clocks (an off layer; a layer that has finished its line) every
    // register keeps its value, so skipping the block is the same hardware: the
    // simulation just doesn't walk through it. (It works because Verilator keeps the
    // block in one piece: -fno-split, see the Makefile.)
    wire active_now = v_pend | f_pend | vgrant | fgrant | e_on | f_on | start | reset;
    always @(posedge clk) if (ENABLE && active_now) begin
        // ---- A byte arrives -------------------------------------------------
        if (v_pend) begin
            case (v_slot)
                4'd0: begin g_m0 <= vdata; g_gotm[0] <= 1'b1; end
                4'd1: begin
                    g_m1 <= vdata;
                    g_gotm[1] <= 1'b1;
                    // the tile's bytes for this row: TILEBASE + number x tile size + row x row size
                    idx10    = {vdata[1:0], g_m0};
                    trow_v   = vdata[3] ? (l_trow_max - l_trow) : l_trow;
                    rb_log   = {1'b0, l_depth} + {2'b0, l_tw16};
                    tb_log   = rb_log + (l_th16 ? 3'd4 : 3'd3);
                    tile_off = {17'd0, idx10} << tb_log;
                    row_addr <= {tilebase, 9'd0} + tile_off[16:0] + ({13'd0, trow_v} << rb_log);
                end
                default: begin
                    g_data[63 - 8 * v_slot[2:0] -: 8] <= vdata;
                    g_gotd <= g_gotd + 4'd1;
                end
            endcase
        end
        if (f_pend) begin
            g_data[63:56] <= fdata;
            g_gotd <= 4'd1;
        end
        v_pend <= vgrant;
        f_pend <= fgrant;

        // ---- Asked: step on -------------------------------------------------
        if (vgrant) begin
            case (f_step)
                S_MAP0: begin v_slot <= 4'd0; f_step <= S_MAP1; end
                S_MAP1: begin v_slot <= 4'd1; f_step <= S_DATA; end
                default: begin
                    v_slot <= {1'b1, f_k};
                    if ({1'b0, f_k} == nbytes - 4'd1) f_step <= S_ASKED;
                    else f_k <= f_k + 3'd1;
                end
            endcase
        end
        if (fgrant) f_step <= S_ASKED;

        // ---- Emit one pixel -------------------------------------------------
        if (e_on) begin
            if (e_skip != 3'd0) begin
                e_skip <= e_skip - 3'd1;
            end else begin
                lb[{l_buf, px}] <= pixel_idx(e_data[63:56], e_col, e_inv, l_mode, l_depth);
                px <= px + 10'd1;
                if (px == last_px) f_on <= 1'b0;       // the line is complete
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

        // ---- The fetched group -> the emitter; start the next one --------------
        if (load && f_on) begin
            e_data <= (l_mode == M_TILE && hflip) ? flip_px(g_data, l_depth) : g_data;
            e_col  <= (l_mode == M_BMP) ? {bmp_pal, 4'd0} : g_m1;
            e_inv  <= cursor_at;
            e_cnt  <= 4'd8;
            e_on   <= 1'b1;
            text_col <= text_col + 7'd1;
            g_gotd <= 4'd0;
            f_k    <= 3'd0;
            groups_left <= groups_left - 8'd1;
            if (groups_left == 8'd1) f_on <= 1'b0;     // (the emitter finishes the line)
            if (l_mode == M_BMP) begin
                row_addr <= row_addr + {13'd0, nbytes};
                f_step   <= S_DATA;
            end else if (l_tw16 && !half) begin        // the same tile's right half: same map entry
                half   <= 1'b1;
                f_step <= S_DATA;
            end else begin
                next_col = (col + 8'd1) & l_colmask;
                half     <= 1'b0;
                col      <= next_col;
                map_addr <= l_rowaddr + {8'd0, next_col, 1'b0};
                g_gotm   <= 2'b00;
                f_step   <= S_MAP0;
            end
        end

        // ---- A new line --------------------------------------------------------
        if (start) begin
            sy     = vscale_line(line, config_r[5]);
            th16   = config_r[7] | (config_r[1:0] == M_TEXT);
            mw_log = 4'd5 + {2'd0, mapsize[1:0]};
            h_log  = 4'd5 + {2'd0, mapsize[3:2]} + (th16 ? 4'd4 : 4'd3);   // log2(map height in pixels)
            h_size = 13'd1 << h_log;
            l_mode    <= config_r[1:0];
            l_depth   <= config_r[3:2];
            l_hscale  <= config_r[4];
            l_tw16    <= config_r[6] & (config_r[1:0] == M_TILE);
            l_th16    <= th16;
            l_trow_max <= th16 ? 4'd15 : 4'd7;
            l_buf     <= line[0];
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
            if (config_r[6] & (config_r[1:0] == M_TILE)) begin
                col_v = {2'd0, hscroll[9:4]} & ((8'd32 << mapsize[1:0]) - 8'd1);
                half <= hscroll[3];
            end else begin
                col_v = {1'd0, hscroll[9:3]} & ((8'd32 << mapsize[1:0]) - 8'd1);
                half <= 1'b0;
            end
            l_rowaddr <= rowaddr_v;
            col       <= col_v;
            map_addr  <= rowaddr_v + {8'd0, col_v, 1'b0};
            // a bitmap: its line starts at TILEBASE + line x (bytes per line: 40 or 80, x bits per pixel)
            bmp_row  = ({8'd0, sy} << 2) + {8'd0, sy};                       // sy x 5 ...
            row_addr <= {tilebase, 9'd0} + (bmp_row << (4'd3 + {3'd0, ~config_r[4]} + {2'd0, config_r[3:2]}));
            e_skip   <= (config_r[1:0] == M_BMP) ? 3'd0 : hscroll[2:0];
            groups_left <= (config_r[4] ? 8'd40 : 8'd80) +
                           ((config_r[1:0] != M_BMP && hscroll[2:0] != 3'd0) ? 8'd1 : 8'd0);
            f_on   <= (config_r[1:0] != M_OFF);
            f_step <= (config_r[1:0] == M_BMP) ? S_DATA : S_MAP0;
            f_k    <= 3'd0;
            g_gotm <= 2'b00;
            g_gotd <= 4'd0;
            v_pend <= 1'b0;
            f_pend <= 1'b0;
            e_on   <= 1'b0;
            px     <= 10'd0;
            text_col <= 7'd0;
        end

        if (reset) begin
            f_on   <= 1'b0;
            e_on   <= 1'b0;
            v_pend <= 1'b0;
            f_pend <= 1'b0;
            l_mode <= M_OFF;
        end
    end

    function [8:0] vscale_line(input [8:0] y, input vs);
        vscale_line = vs ? {1'b0, y[8:1]} : y;
    endfunction

endmodule

`default_nettype wire

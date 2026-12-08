// ============================================================================
// Mirage 64 — sprites.v: 64 hardware sprites
// ============================================================================
// A sprite is a small picture (8 to 64 pixels wide and tall) that the chip
// draws at any position, on top of (or between, or behind) the layers. Moving
// it is changing two numbers: no pixels move in video memory. Every game
// character of the 1980s was one.
//
// Like the layers, the sprite engine draws ONE LINE AHEAD into a line buffer:
// while the beam shows line y, it goes through the 64 sprites, and draws the
// row of each sprite that is on line y+1. A pixel of the buffer holds the
// palette index, the sprite's depth (Z) and its collision mask.
//
// The attributes, 8 bytes per sprite (VERA's layout), at video address
// $1F800 + 8 x n (inside the chip; the CPU reaches them through the ports):
//   +0  image address bits 12..5      (the image: 32-byte aligned, anywhere below $1E000)
//   +1  bits 3..0 image address 16..13; bit 7: 8 bits per pixel (else 4)
//   +2  X bits 7..0     +3  X bits 9..8   (0..1023: 1000 = 24 pixels left of the edge)
//   +4  Y bits 7..0     +5  Y bits 9..8
//   +6  bits 7..4 collision mask; bits 3..2 Z: 0 off, 1 behind layer 0,
//       2 between the layers, 3 in front; bit 1 flip upside down; bit 0 sideways
//   +7  bits 7..6 height, 5..4 width (8, 16, 32, 64); bits 3..0 palette offset
//       (4-bit pixels: color = offset x 16 + pixel)
// The image: rows of pixels, the leftmost in the top bits, 4 or 8 bits each.
//
// Overlaps: sprites are drawn in order 0..63 and a pixel already taken by a
// lower-numbered sprite stays (sprite 0 is on top of the others, whatever their
// Z). Where two sprites' pixels overlap and their collision masks share a bit,
// those bits are collected; at the end of the picture, video.v reports them.
//
// The budget: a line has 800 clocks. Going through the 64 sprites costs 2 each;
// drawing costs about a clock per pixel (+ waiting for video memory, shared with
// the CPU and the layers). Sprites that don't get their turn before the next
// line starts are simply not drawn on that line: the highest numbers first.
// ============================================================================

`default_nettype none

module sprites #(
    parameter ENABLE = 1                // 0: no sprites, ever (build profiles, system_top.v)
) (
    input  wire        clk,
    input  wire        reset,

    input  wire        enable,       // SPRITES bit 0
    input  wire        double,       // SPRITES bit 1: coordinates 320x240, pixels doubled

    // When: draw screen line `line` (0..479) into buffer line[0]
    input  wire        start,
    input  wire [8:0]  line,
    input  wire        sbuf,         // ... into this buffer (video.v: doubled lines draw once per pair)

    // The CPU's way to the attributes (through the ports, in video.v)
    input  wire        cpu_en,       // the CPU's port uses the attributes on this clock
    input  wire        cpu_we,
    input  wire [8:0]  cpu_addr,
    input  wire [7:0]  cpu_wdata,
    output wire [7:0]  cpu_rdata,

    // Video memory (through the arbiter in video.v)
    output wire        vreq,
    output wire [16:0] vaddr,
    input  wire        vgrant,       // our request was taken on this clock
    input  wire        vvalid,       // a byte of ours arrives (vdata), oldest request first
    input  wire [7:0]  vdata,

    // The picture: reads buffer disp_buf at pixel disp_x; clears behind itself
    input  wire        disp_buf,
    input  wire [9:0]  disp_x,       // (already halved when doubled)
    input  wire        disp_clear,   // this pixel has been shown: clear it
    output reg  [9:0]  disp_q,       // {Z, palette index}

    // Collisions: masks that met since the last frame_end
    input  wire        frame_end,
    output reg  [3:0]  collided,     // the masks that met in the last picture
    output wire        meeting       // ... in this one, so far (for the interrupt at frame_end)
);

    // ---- The attributes: 64 x 8 bytes, in two block RAMs ---------------------------
    // Bytes 0-3 of each sprite in attr_lo, bytes 4-7 in attr_hi: 64 x 32 bits each,
    // one block RAM each on the FPGA. The CPU writes a byte at a time (the block
    // RAM's byte lanes); the CPU and the renderer share ONE read port (below,
    // after the renderer's state): a CPU access wins, the renderer waits a clock.
    // (no_rw_check: a read and a write of the same word never meet: the renderer
    // waits while the CPU writes, and the CPU's own reads aren't writes.)
    (* no_rw_check *) reg [31:0] attr_lo [0:63];
    (* no_rw_check *) reg [31:0] attr_hi [0:63];
    integer i;
    initial for (i = 0; i < 64; i = i + 1) begin attr_lo[i] = 32'd0; attr_hi[i] = 32'd0; end   // (all off at power-on)

    always @(posedge clk) begin
        if (cpu_we) begin
            case (cpu_addr[2:0])
                3'd0: attr_lo[cpu_addr[8:3]][7:0]   <= cpu_wdata;
                3'd1: attr_lo[cpu_addr[8:3]][15:8]  <= cpu_wdata;
                3'd2: attr_lo[cpu_addr[8:3]][23:16] <= cpu_wdata;
                3'd3: attr_lo[cpu_addr[8:3]][31:24] <= cpu_wdata;
                3'd4: attr_hi[cpu_addr[8:3]][7:0]   <= cpu_wdata;
                3'd5: attr_hi[cpu_addr[8:3]][15:8]  <= cpu_wdata;
                3'd6: attr_hi[cpu_addr[8:3]][23:16] <= cpu_wdata;
                default: attr_hi[cpu_addr[8:3]][31:24] <= cpu_wdata;
            endcase
        end
    end

    // ---- The two line buffers: one being drawn, one being shown -------------------
    // Each pixel: {Z (2), collision mask (4), palette index (8)}; 0 = nothing.
    reg [13:0] sb0 [0:1023];
    reg [13:0] sb1 [0:1023];
    initial for (i = 0; i < 1024; i = i + 1) begin sb0[i] = 14'd0; sb1[i] = 14'd0; end

    reg        l_buf;                 // the buffer this line is drawn into
    reg        drawing;               // (between start and the last sprite)
    wire [9:0] rmw_addr;              // drawing: the pixel to look at now
    reg        w_on;                  // drawing: write w_data at w_addr
    reg [9:0]  w_addr;
    reg [13:0] w_data;
    reg        c_on;                  // showing: clear c_addr (the pixel shown last)
    reg [9:0]  c_addr;
    reg [13:0] q0, q1;
    reg        disp_buf_q;

    // Buffer 0: drawn into when l_buf = 0 (while drawing), else shown
    // (Only while sprites are on: switched off, the buffers rest. In the FPGA these
    // are the block RAMs' enables; in the simulation, work not done on every clock.)
    wire draw0 = drawing && !l_buf, draw1 = drawing && l_buf;
    wire busy  = ENABLE && (enable | drawing);
    always @(posedge clk) if (busy) begin
        q0 <= sb0[draw0 ? rmw_addr : disp_x];
        if (draw0 ? w_on : (c_on && !disp_buf_q)) sb0[draw0 ? w_addr : c_addr] <= draw0 ? w_data : 14'd0;
    end
    always @(posedge clk) if (busy) begin
        q1 <= sb1[draw1 ? rmw_addr : disp_x];
        if (draw1 ? w_on : (c_on && disp_buf_q)) sb1[draw1 ? w_addr : c_addr] <= draw1 ? w_data : 14'd0;
    end
    always @(posedge clk) begin
        disp_buf_q <= disp_buf;
        c_on       <= disp_clear & busy;
        c_addr     <= disp_x;
    end
    always @(*) disp_q = disp_buf_q ? {q1[13:12], q1[7:0]} : {q0[13:12], q0[7:0]};
    /* verilator lint_off UNUSEDSIGNAL */
    wire [13:0] q_draw = l_buf ? q1 : q0;       // (its Z isn't needed here)
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- Going through the sprites ---------------------------------------------------
    localparam [1:0] S_IDLE = 2'd0, S_READ = 2'd1, S_CHECK = 2'd2, S_DRAW = 2'd3;
    reg [1:0]  state;
    reg [6:0]  sidx;                  // the sprite (64 = done)
    // The read port: the CPU's word if it's reading or writing this clock, else
    // the renderer's sprite. The word arrives the next clock: `a` for the
    // renderer (in S_CHECK), the addressed byte for the CPU (cpu_rdata).
    reg [31:0] q_lo, q_hi;
    reg [2:0]  cpu_lane;
    wire [5:0] rd_idx = cpu_en ? cpu_addr[8:3] : sidx[5:0];
    always @(posedge clk) begin
        q_lo <= attr_lo[rd_idx];
        q_hi <= attr_hi[rd_idx];
        if (cpu_en) cpu_lane <= cpu_addr[2:0];
    end
    /* verilator lint_off UNUSEDSIGNAL */
    wire [63:0] a = {q_hi, q_lo};     // its attributes (unused bits: X/Y above bit 9, +1 bits 6..4)
    /* verilator lint_on UNUSEDSIGNAL */
    assign cpu_rdata = a[8 * cpu_lane +: 8];
    reg [8:0]  l_line;                // the line, in sprite coordinates
    reg [9:0]  l_last;                // the last pixel across (319 or 639)

    // The sprite being drawn
    reg [16:0] d_addr;                // the next byte to fetch
    reg        d_back;                // flipped sideways: bytes from the end
    reg [6:0]  f_left;                // bytes still to fetch
    reg [6:0]  p_left;                // pixels still to draw
    reg [9:0]  x;                     // the next pixel's position (wraps at 1024)
    reg        bpp8, sub;
    reg [3:0]  pal, mask;
    reg [1:0]  z;

    // A small queue of fetched bytes. Video memory answers late (vram.v), so
    // several requests are on their way at once: never more than the queue can
    // still take.
    reg [7:0]  fifo [0:7];
    reg [2:0]  f_wp, f_rp;
    reg [3:0]  f_cnt;                 // bytes in the queue
    reg [3:0]  o_cnt;                 // requests on their way (ours, including a line's leftovers)
    reg [3:0]  drop;                  // answers still due from an earlier line: thrown away

    assign vreq  = ENABLE && (state == S_DRAW) && (f_left != 7'd0) && (f_cnt + o_cnt < 4'd8);
    assign vaddr = d_addr;

    // The next pixel, from the front of the queue
    wire [7:0] fb     = fifo[f_rp];
    wire [3:0] nib    = (sub ^ d_back) ? fb[3:0] : fb[7:4];
    wire       have   = (state == S_DRAW) && (f_cnt != 4'd0) && (p_left != 7'd0);
    wire       v_in   = vvalid && (drop == 4'd0);   // a byte for the queue
    wire [7:0] pix    = bpp8 ? fb : ((nib == 4'd0) ? 8'd0 : {pal, nib});
    wire       on_scr = (x <= l_last);
    assign rmw_addr = x;

    // The pipeline's second step: the pixel looked at on the last clock
    reg        p_on;
    reg [9:0]  p_addr;
    reg [7:0]  p_pix;
    reg [3:0]  p_mask;
    reg [1:0]  p_z;
    reg [3:0]  coll;                  // masks that met in this picture
    assign meeting = (coll != 4'd0);

    reg [6:0]  h_px, w_px;            // (temporaries for S_CHECK)
    reg [9:0]  dy;
    reg [5:0]  row;
    reg [2:0]  rb_log;

    // Only on clocks where something can change (speed pass; see layer.v): drawing,
    // the pipeline's last write, a byte arriving, a new line, the picture's end, a reset.
    wire active_now = (state != S_IDLE) | drawing | p_on | w_on | (o_cnt != 4'd0) | vgrant | start | frame_end | reset;
    always @(posedge clk) if (ENABLE && active_now) begin
        // ---- The pipeline's second step: write, unless a lower-numbered sprite was there
        w_on <= 1'b0;
        if (p_on) begin
            if (q_draw[7:0] == 8'd0) begin
                w_on   <= 1'b1;
                w_addr <= p_addr;
                w_data <= {p_z, p_mask, p_pix};
            end else begin
                coll <= coll | (p_mask & q_draw[11:8]);
            end
        end
        p_on <= 1'b0;

        // ---- A fetched byte arrives -----------------------------------------------
        if (vvalid && drop != 4'd0) drop <= drop - 4'd1;
        if (v_in) begin
            fifo[f_wp] <= vdata;
            f_wp <= f_wp + 3'd1;
        end
        o_cnt <= o_cnt + {3'd0, vgrant} - {3'd0, vvalid};
        if (vgrant) begin
            d_addr <= d_back ? d_addr - 17'd1 : d_addr + 17'd1;
            f_left <= f_left - 7'd1;
        end

        // ---- Draw a pixel -----------------------------------------------------------
        if (have) begin
            if (pix != 8'd0 && on_scr) begin
                p_on   <= 1'b1;
                p_addr <= x;
                p_pix  <= pix;
                p_mask <= mask;
                p_z    <= z;
            end
            x      <= x + 10'd1;
            p_left <= p_left - 7'd1;
            if (bpp8 || sub) f_rp <= f_rp + 3'd1;
            sub <= bpp8 ? 1'b0 : ~sub;
        end
        f_cnt <= f_cnt + {3'd0, v_in} - {3'd0, have && (bpp8 || sub)};

        // ---- Through the sprites ----------------------------------------------------------
        case (state)
            S_READ: begin                  // (the word arrives in S_CHECK; a CPU access first)
                if (!cpu_en) state <= S_CHECK;
            end
            S_CHECK: begin
                // a = {+7, +6, ... +0}: +0 is bits 7..0
                h_px   = 7'd8 << a[63:62];
                w_px   = 7'd8 << a[61:60];
                dy     = {1'b0, l_line} - {a[41:40], a[39:32]};          // line - Y (wraps)
                if (a[51:50] != 2'd0 && dy < {3'd0, h_px}) begin
                    row    = a[49] ? (h_px[5:0] - 6'd1 - dy[5:0]) : dy[5:0];   // flipped upside down?
                    rb_log = 3'd3 + {1'b0, a[61:60]} - (a[15] ? 3'd0 : 3'd1);     // log2(bytes per row)
                    d_back <= a[48];
                    d_addr <= {a[11:8], a[7:0], 5'd0} + ({11'd0, row} << rb_log) +
                              (a[48] ? ((17'd1 << rb_log) - 17'd1) : 17'd0);
                    f_left <= 7'd1 << rb_log;
                    p_left <= w_px;
                    x      <= {a[25:24], a[23:16]};
                    bpp8   <= a[15];
                    pal    <= a[59:56];
                    mask   <= a[55:52];
                    z      <= a[51:50];
                    sub    <= 1'b0;
                    state  <= S_DRAW;
                end else begin
                    sidx  <= sidx + 7'd1;
                    state <= (sidx == 7'd63) ? S_IDLE : S_READ;
                end
            end
            S_DRAW: begin
                // done: all pixels drawn (the pipeline's last write finishes on its own)
                if (p_left == 7'd0 || (have && p_left == 7'd1)) begin
                    sidx  <= sidx + 7'd1;
                    state <= (sidx == 7'd63) ? S_IDLE : S_READ;
                    f_left <= 7'd0;
                end
            end
            default: ;
        endcase
        if (state == S_IDLE && !p_on) drawing <= 1'b0;

        // ---- A new line -----------------------------------------------------------------
        if (start) begin
            l_line  <= double ? {1'b0, line[8:1]} : line;
            l_last  <= double ? 10'd319 : 10'd639;
            l_buf   <= sbuf;
            sidx    <= 7'd0;
            state   <= enable ? S_READ : S_IDLE;
            drawing <= enable;
            f_left  <= 7'd0;
            p_left  <= 7'd0;
            f_wp    <= 3'd0;
            f_rp    <= 3'd0;
            f_cnt   <= 4'd0;
            // whatever is still on its way belongs to the old line: drop it
            drop    <= o_cnt + {3'd0, vgrant} - {3'd0, vvalid};
        end

        if (frame_end) begin
            collided <= coll;
            coll     <= 4'd0;
        end

        if (reset) begin
            state    <= S_IDLE;
            drawing  <= 1'b0;
            o_cnt    <= 4'd0;
            drop     <= 4'd0;
            p_on     <= 1'b0;
            w_on     <= 1'b0;
            coll     <= 4'd0;
            collided <= 4'd0;
            f_cnt    <= 4'd0;
        end
    end

endmodule

`default_nettype wire

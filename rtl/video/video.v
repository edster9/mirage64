// ============================================================================
// Mirage 64 — video.v: the video chip (registers at $D000-$D0FF)
// ============================================================================
// Modelled on the Commander X16's VERA: the chip has its OWN 128 KB of video
// memory, and the 6502 reaches it only through a few registers ("ports").
// Video costs the CPU no address space at all.
//
//   Two identical ports into video memory (VERA has two as well):
//   $D000 ADDR0_L  port 0 (for programs): address bits 7..0
//   $D001 ADDR0_M  bits 15..8
//   $D002 ADDR0_H  bit 0 = address bit 16; bits 7..4 = auto-increment step:
//                  0:0 1:1 2:2 3:4 4:8 5:16 6:32 7:64 8:128 9:256 10:512
//                  11:40 12:80 13:160 14:320 15:640
//   $D003 DATA0    read/write the byte at ADDR0; then ADDR0 += step.
//                  (Reads come from a byte fetched AHEAD of time, so they are
//                  instant even though video memory is slow to start a read.)
//   $D004-$D007    port 1, the same (ADDR1_L/M/H, DATA1): the kernel's screen
//                  driver uses it, so printing never moves a program's ADDR0.
//   $D008 MODE     bit 0 = 40 columns (else 80); bit 7 = show the test pattern
//                  (chosen by the board switches) instead of text
//   $D009 SCROLL   which map row is shown at the top of the screen (0..31)
//   $D00A CURSOR_X column (0..79)          $D00B CURSOR_Y  screen row (0..29)
//   $D00C CURSOR   bit 0 = on, bit 1 = blink, bit 2 = underline (else block)
//   $D00D MAPBASE  text map location: video address = MAPBASE * $2000
//   $D00E FRAME    (read) counts frames: +1 every 1/60 s
//   $D00F LINE     (read) scanline the beam is on, bits 7..0
//   $D010 LINE_HI  (read) bits 1..0 = scanline bits 9..8
//
//   Interrupts (Phase 10), at the same addresses as on the C64's VIC-II chip, so
//   C64 raster-interrupt code works unchanged:
//   $D011 RASTER_HI write: bit 7 = bit 8 of the raster line to interrupt on
//                   read:  bit 7 = bit 8 of the scanline the beam is on
//   $D012 RASTER    write: the raster line to interrupt on, bits 7..0 (0..511)
//                   read:  the scanline the beam is on, bits 7..0
//   $D019 ISR       which interrupts have happened (1 = yes). Write 1s to
//                   clear them ("acknowledge"); 0 bits are left alone.
//                   bit 0 RASTER: the raster line is about to be drawn
//                   bit 3 VSYNC:  the picture is finished (line 479 drawn)
//                   bit 7 (read): an enabled interrupt is waiting
//   $D01A IEN       which of them interrupt the CPU (same bits)
//
//   (The registers repeat every 64 bytes: $D040 = $D000.)
//
// The video memory is a separate chip on the motherboard (system_top.v): the
// vram_* pins are its bus. On the real board it is the SDRAM module.
//
// Video memory map (17-bit addresses):
//   $00000-$1DFFF  general video memory (SDRAM on the board); text map at MAPBASE
//                  text cell (row, col) = MAPBASE*$2000 + row*256 + col*2:
//                  +0 = character code, +1 = colors (low nibble foreground,
//                  high nibble background: palette entries 0..15)
//   $1E000-$1EFFF  font: 256 characters x 16 bytes (inside the chip)
//   $1F000-$1F1FF  palette: 256 colors x 2 bytes: +0 = GGGGBBBB, +1 = 0000RRRR
//
// Picture: 640x480 at 60 Hz, 80x30 characters of 8x16 pixels, or 40x30 with
// every pixel doubled sideways. The map is 32 rows tall: hardware scrolling
// shows rows SCROLL..SCROLL+29 (wrapping around).
//
// How a pixel is made (one pixel per clock, 4 pipeline stages):
//
//   beam (x,y) -> [line buffer] -> char+colors -> [font] -> 8 pixels -> pick one
//              -> fg or bg color index -> [palette] -> 12-bit RGB -> pins
//
// The line buffer is filled one scanline AHEAD by the fetcher, from video
// memory, through the same single memory port the CPU uses (CPU first). That is
// what lets the slow SDRAM sit behind it on the real board.
// Priority for that port: port 1, then port 0, then the fetcher (which has
// ~500 spare clocks per scanline, so it never misses its deadline).
// ============================================================================

`default_nettype none

module video #(
    parameter FONT_FILE   = "build/video/font.hex",
    parameter PAL_LO_FILE = "build/video/palette_lo.hex",
    parameter PAL_HI_FILE = "build/video/palette_hi.hex"
) (
    input  wire       clk,
    input  wire       reset,

    // ---- CPU side (like the other chips: registered reads, gated by cpu_ce)
    input  wire       en,        // CPU clock enable
    input  wire [5:0] addr,      // register number (CPU address bits 5..0)
    input  wire       re,        // commit a CPU read (one CPU cycle after it; see system_top) ...
    input  wire [5:0] re_addr,   // ... of this register
    input  wire       we,        // the CPU writes this chip in this (enabled) cycle
    input  wire [7:0] din,
    output reg  [7:0] dout,

    input  wire [2:0] sw,        // board switches: which test pattern

    output wire       irq,       // interrupt request (to the IRQ line)

    // ---- The video memory bus (to vram.v on the motherboard; SDRAM on the board).
    //      "Request now, data valid later": see vram.v.
    output wire        vram_req,
    output wire        vram_we,
    output wire [16:0] vram_addr,
    output wire [7:0]  vram_wdata,
    input  wire [7:0]  vram_rdata,
    input  wire        vram_rvalid,

    // ---- The monitor connector
    output reg        hsync_n,
    output reg        vsync_n,
    output reg  [3:0] r,
    output reg  [3:0] g,
    output reg  [3:0] b
);

    // ========================================================================
    // Beam timing (640x480 @ 60 Hz)
    // ========================================================================
    wire [9:0] beam_x, beam_y;
    wire       active, hs_n, vs_n, frame_start;

    vga_timing timing (
        .clk         (clk),
        .reset       (reset),
        .x           (beam_x),
        .y           (beam_y),
        .active      (active),
        .hsync_n     (hs_n),
        .vsync_n     (vs_n),
        .frame_start (frame_start)
    );

    reg [7:0] frame_count;
    always @(posedge clk) begin
        if (reset)            frame_count <= 8'd0;
        else if (frame_start) frame_count <= frame_count + 8'd1;
    end

    // ========================================================================
    // Registers
    // ========================================================================
    reg        mode40, test_mode;
    reg [4:0]  scroll;
    reg [6:0]  cur_x;
    reg [4:0]  cur_y;
    reg        cur_on, cur_blink, cur_under;
    reg [3:0]  map_base;
    reg [8:0]  raster;           // the raster interrupt's line
    reg [3:0]  ien;              // interrupt enables (bit 0 RASTER, bit 3 VSYNC)

    always @(posedge clk) begin
        if (reset) begin
            mode40 <= 1'b0;  test_mode <= 1'b0;
            scroll <= 5'd0;  map_base <= 4'd0;
            cur_x <= 7'd0;   cur_y <= 5'd0;
            cur_on <= 1'b0;  cur_blink <= 1'b1;  cur_under <= 1'b0;
            raster <= 9'd0;  ien <= 4'd0;
        end else if (we) begin
            case (addr)
                6'd8:  begin mode40 <= din[0]; test_mode <= din[7]; end
                6'd9:  scroll   <= din[4:0];
                6'd10: cur_x    <= din[6:0];
                6'd11: cur_y    <= din[4:0];
                6'd12: begin cur_on <= din[0]; cur_blink <= din[1]; cur_under <= din[2]; end
                6'd13: map_base <= din[3:0];
                6'd17: raster[8]   <= din[7];
                6'd18: raster[7:0] <= din;
                6'd26: ien      <= {din[3], 2'd0, din[0]};
                default: ;                    // 0-7: the ports (below); others: read-only or unused
            endcase
        end
    end

    // ========================================================================
    // Interrupts
    // ========================================================================
    // RASTER: when the visible part of the line BEFORE the raster line ends.
    // Then comes the horizontal blanking (160 clocks, nothing is drawn), so a
    // short interrupt handler can change colors before its line appears.
    // VSYNC: the same moment for line 480: the picture is complete, and 45 lines
    // of blanking follow (~1.4 ms: the time to change things without tearing).
    wire [9:0] next_line  = (beam_y == 10'd524) ? 10'd0 : beam_y + 10'd1;
    wire       line_ends  = (beam_x == 10'd640);
    wire       raster_hit = line_ends && (next_line == {1'b0, raster});
    wire       vsync_hit  = line_ends && (next_line == 10'd480);

    reg [3:0] isr;               // the interrupts that have happened
    assign irq = |(isr & ien);

    // Acknowledge = write 1s to ISR. A new event in the same clock wins (it is
    // written later), so an interrupt is never lost: the lesson of the timer
    // (Phase 9), where a read cleared a flag that had just been set again.
    always @(posedge clk) begin
        if (we && addr == 6'd25) isr <= isr & ~{din[3], 2'd0, din[0]};
        if (raster_hit) isr[0] <= 1'b1;
        if (vsync_hit)  isr[3] <= 1'b1;
        if (reset)      isr <= 4'd0;
    end

    // ========================================================================
    // The two data ports
    // ========================================================================
    wire [16:0] p0_addr, p1_addr, p0_op_addr, p1_op_addr;
    wire [3:0]  p0_step, p1_step;
    wire [7:0]  p0_data, p1_data, p0_wdata, p1_wdata;
    wire        p0_want, p1_want, p0_we, p1_we;
    wire        p0_grant = p0_want & ~p1_want;   // port 1 (the kernel) goes first
    wire        p1_grant = p1_want;
    wire        p0_done, p1_done;
    wire [7:0]  rd_value;                        // the finished read's byte (for whichever port)

    video_port port0 (
        .clk (clk), .reset (reset),
        .wr_l (we && addr == 6'd0), .wr_m (we && addr == 6'd1), .wr_h (we && addr == 6'd2),
        .wr_data (we && addr == 6'd3), .rd_data (re && re_addr == 6'd3), .din (din),
        .addr (p0_addr), .step_code (p0_step), .data0 (p0_data),
        .want (p0_want), .op_we (p0_we), .op_addr (p0_op_addr), .op_wdata (p0_wdata),
        .grant (p0_grant), .rd_done (p0_done), .rd_value (rd_value)
    );

    video_port port1 (
        .clk (clk), .reset (reset),
        .wr_l (we && addr == 6'd4), .wr_m (we && addr == 6'd5), .wr_h (we && addr == 6'd6),
        .wr_data (we && addr == 6'd7), .rd_data (re && re_addr == 6'd7), .din (din),
        .addr (p1_addr), .step_code (p1_step), .data0 (p1_data),
        .want (p1_want), .op_we (p1_we), .op_addr (p1_op_addr), .op_wdata (p1_wdata),
        .grant (p1_grant), .rd_done (p1_done), .rd_value (rd_value)
    );

    // The operation chosen this clock (at most one port's)
    wire        op_valid    = p0_want | p1_want;
    wire        op_we       = p1_grant ? p1_we : p0_we;
    wire [16:0] op_addr     = p1_grant ? p1_op_addr : p0_op_addr;
    wire [7:0]  op_wdata    = p1_grant ? p1_wdata : p0_wdata;
    wire        op_internal = (op_addr[16:13] == 4'hF);      // $1E000-$1FFFF: inside the chip
    wire        op_font     = (op_addr[16:12] == 5'h1E);     // $1E000-$1EFFF
    wire        op_pal      = (op_addr[16:9]  == 8'hF8);     // $1F000-$1F1FF

    // ========================================================================
    // Video memory: one port, shared by the CPU ports (first) and the fetcher
    // ========================================================================
    wire        fetch_want;
    wire [16:0] fetch_addr;
    wire        cpu_vram = op_valid & ~op_internal;
    assign      vram_req   = cpu_vram | fetch_want;
    assign      vram_we    = cpu_vram & op_we;
    assign      vram_addr  = cpu_vram ? op_addr : fetch_addr;
    assign      vram_wdata = op_wdata;
    wire        fetch_granted = fetch_want & ~cpu_vram;

    // Whose read is coming back next clock: 0 = fetcher, 1 = port 0, 2 = port 1
    localparam [1:0] OWN_FETCH = 2'd0, OWN_P0 = 2'd1, OWN_P1 = 2'd2;
    reg [1:0] rd_owner;
    always @(posedge clk) rd_owner <= !cpu_vram ? OWN_FETCH : p1_grant ? OWN_P1 : OWN_P0;

    // (The memory itself, vram.v, sits next to this chip on the motherboard.)

    // ========================================================================
    // Font and palette: small memories INSIDE the chip (block RAM), because the
    // picture needs them on every pixel. Two ports each: the picture reads one,
    // the CPU ports read/write the other.
    // ========================================================================
    reg [7:0] font_mem [0:4095];
    reg [7:0] pal_lo   [0:255];  // GGGGBBBB
    reg [3:0] pal_hi   [0:255];  // RRRR (the CPU sees 0000RRRR)

    initial begin
        $readmemh(FONT_FILE, font_mem);
        $readmemh(PAL_LO_FILE, pal_lo);
        $readmemh(PAL_HI_FILE, pal_hi);
    end

    wire       int_go = op_valid & op_internal;
    reg  [7:0] font_cpu_q, pal_lo_cpu_q;
    reg  [3:0] pal_hi_cpu_q;
    reg        int_rd_valid;     // an internal read finishes this clock ...
    reg        int_rd_p1;        // ... for port 1 (else port 0)
    reg  [1:0] int_kind;         // 0 font, 1 palette low byte, 2 palette high byte, 3 nothing

    always @(posedge clk) begin
        if (int_go & op_we & op_font) font_mem[op_addr[11:0]] <= op_wdata;
        font_cpu_q <= font_mem[op_addr[11:0]];
    end
    always @(posedge clk) begin
        if (int_go & op_we & op_pal & ~op_addr[0]) pal_lo[op_addr[8:1]] <= op_wdata;
        if (int_go & op_we & op_pal &  op_addr[0]) pal_hi[op_addr[8:1]] <= op_wdata[3:0];
        pal_lo_cpu_q <= pal_lo[op_addr[8:1]];
        pal_hi_cpu_q <= pal_hi[op_addr[8:1]];
    end
    always @(posedge clk) begin
        if (reset) int_rd_valid <= 1'b0;
        else       int_rd_valid <= int_go & ~op_we;
        int_rd_p1 <= p1_grant;
        int_kind  <= op_font ? 2'd0 : (op_pal & ~op_addr[0]) ? 2'd1 : op_pal ? 2'd2 : 2'd3;
    end

    wire [7:0] int_value = (int_kind == 2'd0) ? font_cpu_q :
                           (int_kind == 2'd1) ? pal_lo_cpu_q :
                           (int_kind == 2'd2) ? {4'd0, pal_hi_cpu_q} : 8'd0;
    assign rd_value = int_rd_valid ? int_value : vram_rdata;
    assign p0_done  = (int_rd_valid & ~int_rd_p1) | (vram_rvalid & rd_owner == OWN_P0);
    assign p1_done  = (int_rd_valid &  int_rd_p1) | (vram_rvalid & rd_owner == OWN_P1);

    // Register reads (registered, like RAM: valid one CPU cycle later)
    always @(posedge clk) begin
        if (en) begin
            case (addr)
                6'd0:  dout <= p0_addr[7:0];
                6'd1:  dout <= p0_addr[15:8];
                6'd2:  dout <= {p0_step, 3'd0, p0_addr[16]};
                6'd3:  dout <= p0_data;
                6'd4:  dout <= p1_addr[7:0];
                6'd5:  dout <= p1_addr[15:8];
                6'd6:  dout <= {p1_step, 3'd0, p1_addr[16]};
                6'd7:  dout <= p1_data;
                6'd8:  dout <= {test_mode, 6'd0, mode40};
                6'd9:  dout <= {3'd0, scroll};
                6'd10: dout <= {1'b0, cur_x};
                6'd11: dout <= {3'd0, cur_y};
                6'd12: dout <= {5'd0, cur_under, cur_blink, cur_on};
                6'd13: dout <= {4'd0, map_base};
                6'd14: dout <= frame_count;
                6'd15: dout <= beam_y[7:0];
                6'd16: dout <= {6'd0, beam_y[9:8]};
                6'd17: dout <= {beam_y[8], 7'd0};
                6'd18: dout <= beam_y[7:0];
                6'd25: dout <= {irq, 3'd0, isr};
                6'd26: dout <= {4'd0, ien};
                default: dout <= 8'd0;
            endcase
        end
    end

    // ========================================================================
    // The fetcher: copies the next scanline's text cells into the line buffer
    // ========================================================================
    // At the start of every scanline, fetch the cells for the NEXT one (char +
    // colors = 2 bytes each, 80 or 40 cells). Each read waits for rvalid, so a
    // slower memory just takes longer; 800 clocks per line leave lots of room.
    reg [15:0] linebuf [0:255];  // two halves: [line bit 0][cell] = {colors, char}

    reg        fetching, f_wait, f_phase;
    reg [6:0]  f_idx;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [8:0]  f_line;           // the scanline being fetched (only its text row and bit 0 matter)
    /* verilator lint_on UNUSEDSIGNAL */
    reg [7:0]  f_char;
    wire [6:0] cols_m1   = mode40 ? 7'd39 : 7'd79;
    wire [4:0] f_maprow  = f_line[8:4] + scroll;             // wraps at 32 rows

    assign fetch_want = fetching & ~f_wait;
    assign fetch_addr = {map_base, f_maprow, f_idx, f_phase};

    always @(posedge clk) begin
        if (reset) begin
            fetching <= 1'b0;
            f_wait <= 1'b0;
        end else begin
            if (beam_x == 10'd0 && next_line < 10'd480) begin
                fetching <= 1'b1;
                f_idx    <= 7'd0;
                f_phase  <= 1'b0;
                f_wait   <= 1'b0;
                f_line   <= next_line[8:0];
            end else begin
                if (fetch_granted) f_wait <= 1'b1;
                if (vram_rvalid && rd_owner == OWN_FETCH && fetching) begin
                    f_wait <= 1'b0;
                    if (!f_phase) begin
                        f_char  <= vram_rdata;
                        f_phase <= 1'b1;
                    end else begin
                        linebuf[{f_line[0], f_idx}] <= {vram_rdata, f_char};
                        f_phase <= 1'b0;
                        f_idx   <= f_idx + 7'd1;
                        if (f_idx == cols_m1) fetching <= 1'b0;
                    end
                end
            end
        end
    end

    // ========================================================================
    // The picture pipeline: 4 stages, one pixel per clock
    // ========================================================================
    wire [6:0] col = mode40 ? {1'b0, beam_x[9:4]} : beam_x[9:3];
    wire [2:0] px   = mode40 ? beam_x[3:1] : beam_x[2:0];
    wire cursor_here = cur_on && (col == cur_x) && (beam_y[8:4] == cur_y) &&
                       (!cur_blink || frame_count[4]) &&            // blink: 16 frames on, 16 off
                       (!cur_under || beam_y[3:0] >= 4'd14);        // underline: bottom 2 lines

    wire [3:0] pat_r, pat_g, pat_b;

    test_pattern pattern (
        .x     (beam_x),
        .y     (beam_y),
        .frame (frame_count),
        .sel   (sw),
        .r     (pat_r),
        .g     (pat_g),
        .b     (pat_b)
    );

    // Stage 1: read the cell (char + colors) from the line buffer
    reg [15:0] s1_cell;
    reg [2:0]  s1_px;
    reg [3:0]  s1_line;
    reg        s1_cur, s1_act, s1_hs, s1_vs;
    reg [11:0] s1_pat;
    always @(posedge clk) begin
        s1_cell <= linebuf[{beam_y[0], col}];
        s1_px   <= px;
        s1_line <= beam_y[3:0];
        s1_cur  <= cursor_here;
        s1_act  <= active;
        s1_hs   <= hs_n;
        s1_vs   <= vs_n;
        s1_pat  <= {pat_r, pat_g, pat_b};
    end

    // Stage 2: read the character's pixel row from the font
    reg [7:0]  s2_bits, s2_colors;
    reg [2:0]  s2_px;
    reg        s2_cur, s2_act, s2_hs, s2_vs;
    reg [11:0] s2_pat;
    always @(posedge clk) begin
        s2_bits   <= font_mem[{s1_cell[7:0], s1_line}];
        s2_colors <= s1_cell[15:8];
        s2_px     <= s1_px;
        s2_cur    <= s1_cur;
        s2_act    <= s1_act;
        s2_hs     <= s1_hs;
        s2_vs     <= s1_vs;
        s2_pat    <= s1_pat;
    end

    // Stage 3: pick the pixel, foreground or background color -> palette
    wire       pixel_on  = s2_bits[3'd7 - s2_px] ^ s2_cur;        // the cursor swaps the two colors
    wire [7:0] color_idx = {4'd0, pixel_on ? s2_colors[3:0] : s2_colors[7:4]};
    reg [7:0]  s3_gb;
    reg [3:0]  s3_r;
    reg        s3_act, s3_hs, s3_vs;
    reg [11:0] s3_pat;
    always @(posedge clk) begin
        s3_gb  <= pal_lo[color_idx];
        s3_r   <= pal_hi[color_idx];
        s3_act <= s2_act;
        s3_hs  <= s2_hs;
        s3_vs  <= s2_vs;
        s3_pat <= s2_pat;
    end

    // Stage 4: to the pins (registered: no glitches leave the chip). Black
    // outside the visible area, as a monitor expects.
    always @(posedge clk) begin
        hsync_n <= s3_hs;
        vsync_n <= s3_vs;
        if (!s3_act)        {r, g, b} <= 12'h000;
        else if (test_mode) {r, g, b} <= s3_pat;
        else                {r, g, b} <= {s3_r, s3_gb};
    end

endmodule

`default_nettype wire

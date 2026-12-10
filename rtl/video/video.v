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
//   $D008 MODE     bit 0 = 40 columns (= layer 1's HSCALE); bit 7 = show the
//                  test pattern (chosen by the board switches) instead
//   $D009 SCROLL   which text row is shown at the top (0..31) (= layer 1's VSCROLL / 16)
//   $D00A CURSOR_X column (0..79)          $D00B CURSOR_Y  screen row (0..29)
//   $D00C CURSOR   bit 0 = on, bit 1 = blink, bit 2 = underline (else block)
//   $D00D MAPBASE  text map location: video address = MAPBASE * $2000 (= layer 1's)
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
//   Layers (Phase 10b): two, drawn on top of each other: layer 1 in front
//   (the text screen at power-on), layer 0 behind it. Each pixel shows layer 1,
//   unless it is color 0 (transparent): then layer 0; if that is 0 too: BACKDROP.
//   $D020 BACKDROP  the palette entry where no layer draws (power-on: 0, black)
//   $D030-$D037     layer 0, $D038-$D03F layer 1, 8 registers each:
//     +0 CONFIG     bits 1..0 mode: 0 off, 1 text, 2 tiles, 3 bitmap
//                   bits 3..2 bits per pixel: 0 = 1, 1 = 2, 2 = 4, 3 = 8
//                   bit 4 HSCALE: pixels twice as wide (320 across)
//                   bit 5 VSCALE: pixels twice as tall (240 lines)
//                   bit 6 tiles 16 pixels wide, bit 7 16 tall (else 8)
//     +1 MAPSIZE    bits 1..0 map width, bits 3..2 height: 32, 64, 128, 256 tiles
//     +2 MAPBASE    the map at video address MAPBASE * 512
//     +3 TILEBASE   the tiles (or the bitmap) at TILEBASE * 512
//     +4 HSCROLL_L  the map's pixel column at the left edge, bits 7..0
//     +5 HSCROLL_H  bits 1..0 = HSCROLL bits 9..8; bits 7..4 (bitmaps) palette offset
//     +6 VSCROLL_L  the map's pixel row at the top, bits 7..0
//     +7 VSCROLL_H  bits 1..0 = VSCROLL bits 9..8
//   (layer.v describes the modes and the map entries.)
//
//   Sprites (Phase 10c): 64 of them (sprites.v has the attribute layout)
//   $D021 SPRITES  bit 0 = on; bit 1 = coordinates 320x240, pixels doubled
//   $D01E COLLIDE  (read) the collision masks that met in the last picture
//   ISR/IEN bit 2 SPRCOL: two sprites' pixels met (with a common mask bit) in
//   the picture that just ended
//   Attributes at video address $1F800-$1F9FF (inside the chip), 8 bytes each.
//   Depth: Z 3 in front of everything, layer 1, Z 2, layer 0, Z 1, the backdrop.
//
//   (The registers repeat every 64 bytes: $D040 = $D000.)
//
// The video memory is a separate chip on the motherboard (system_top.v): the
// vram_* pins are its bus. On the real board it is the SDRAM module.
//
// Video memory map (17-bit addresses):
//   $00000-$1DFFF  general video memory (SDRAM on the board): maps, tiles, bitmaps.
//                  The text map at power-on: $00000, cell (row, col) = row*256 + col*2:
//                  +0 = character code, +1 = colors (low nibble foreground,
//                  high nibble background: palette entries 0..15; 0 = transparent)
//   $1E000-$1EFFF  font: 256 characters x 16 bytes (inside the chip)
//   $1F000-$1F1FF  palette: 256 colors x 2 bytes: +0 = GGGGBBBB, +1 = 0000RRRR
//   $1F800-$1F9FF  sprite attributes: 64 x 8 bytes (inside the chip)
//
// How a pixel is made:
//
//   each layer, one line AHEAD: video memory (+ font) -> palette indices -> its line buffer
//   the picture: both line buffers -> front layer unless 0 -> [palette] -> 12-bit RGB -> pins
//
// Video memory has one port, shared: the CPU's ports first (port 1, then port
// 0), then the two layers taking turns.
// ============================================================================

`default_nettype none

module video #(
    parameter HAS_SPRITES = 1,                 // (build profiles: see system_top.v)
    parameter HAS_LAYER0  = 1,
    parameter FONT_FILE   = "build/video/font.hex",
    parameter PAL_FILE    = "build/video/palette.hex"
) (
    input  wire       clk,
    input  wire       reset,

    // ---- CPU side (like the other chips: registered reads, gated by cpu_ce)
    input  wire       en,        // CPU clock enable
    input  wire [5:0] addr,      // register number (CPU address bits 5..0)
    input  wire       re,        // commit a CPU read (one CPU cycle after it; see system_top) ...
    input  wire [5:0] re_addr,   // ... of this register
    input  wire       we,        // the CPU writes this chip in this (enabled) cycle
    input  wire       rmw,       // (Day 9) ... as the write of a read-modify-write (INC $D019)
    input  wire       rd,        // the CPU reads this chip in this cycle (to make it wait: hold)
    input  wire [7:0] din,
    output reg  [7:0] dout,
    output wire       hold,      // 1 = the CPU's next cycle must wait (a data port isn't ready)

    input  wire [2:0] sw,        // board switches: which test pattern

    output wire       irq,       // interrupt request (to the IRQ line)

    // ---- The video memory bus (to vram.v on the motherboard; SDRAM on the board).
    //      "Ask now (if ready), answer later, in order": see vram.v.
    output wire        vram_req,
    input  wire        vram_ready,
    output wire        vram_we,
    output wire [16:0] vram_addr,
    output wire [7:0]  vram_wdata,
    input  wire [7:0]  vram_rdata,
    input  wire        vram_rvalid,

    // ---- The blitter (blitter.v, $D800): its writes and reads of video memory, asked last
    input  wire        blt_vreq,
    input  wire        blt_vwe,             // 1 a write, 0 a read (answered on blt_vrvalid, with vram_rdata)
    input  wire [16:0] blt_vaddr,
    input  wire [7:0]  blt_vdata,
    output wire        blt_vgrant,
    output wire        blt_vrvalid,

    // ---- The monitor connector
    output reg        hsync_n,
    output reg        vsync_n,
    output reg        de,         // 1 = a visible pixel (HDMI needs it; VGA monitors don't)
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
    reg        test_mode;
    reg [6:0]  cur_x;
    reg [4:0]  cur_y;
    reg        cur_on, cur_blink, cur_under;
    reg [8:0]  raster;           // the raster interrupt's line
    reg [3:0]  ien;              // interrupt enables (bit 0 RASTER, bit 3 VSYNC)
    reg [7:0]  backdrop;
    reg [1:0]  spr_ctrl;         // SPRITES: bit 0 on, bit 1 doubled
    wire [3:0] spr_coll;         // the sprites' collision masks that met in the last picture
    wire       spr_meeting;      // ... in this one, so far
    // The layers' registers ([0] = layer 0, [1] = layer 1)
    reg [7:0]  l_config   [0:1];
    reg [3:0]  l_mapsize  [0:1];
    reg [7:0]  l_mapbase  [0:1];
    reg [7:0]  l_tilebase [0:1];
    reg [9:0]  l_hscroll  [0:1];
    reg [9:0]  l_vscroll  [0:1];
    reg [3:0]  l_bmppal   [0:1];
    reg [7:0]  late_count;        // LATE $D022: lines a layer hadn't finished in time (below)

    always @(posedge clk) begin
        if (we) begin
            case (addr)
                // (the text screen's registers from Phase 5: now names for parts of layer 1's)
                6'd8:  begin l_config[1][4] <= din[0]; test_mode <= din[7]; end
                6'd9:  l_vscroll[1] <= {1'b0, din[4:0], 4'd0};
                6'd10: cur_x    <= din[6:0];
                6'd11: cur_y    <= din[4:0];
                6'd12: begin cur_on <= din[0]; cur_blink <= din[1]; cur_under <= din[2]; end
                6'd13: l_mapbase[1] <= {din[3:0], 4'd0};
                6'd17: raster[8]   <= din[7];
                6'd18: raster[7:0] <= din;
                6'd26: ien      <= {din[3], din[2], 1'b0, din[0]};
                6'd32: backdrop <= din;
                6'd33: spr_ctrl <= din[1:0];
                default: ;                    // 0-7: the ports (below); others: read-only or unused
            endcase
            if (addr[5:4] == 2'b11) begin     // $D030-$D03F: the layers
                case (addr[2:0])
                    3'd0: l_config[addr[3]]   <= din;
                    3'd1: l_mapsize[addr[3]]  <= din[3:0];
                    3'd2: l_mapbase[addr[3]]  <= din;
                    3'd3: l_tilebase[addr[3]] <= din;
                    3'd4: l_hscroll[addr[3]][7:0] <= din;
                    3'd5: begin l_hscroll[addr[3]][9:8] <= din[1:0]; l_bmppal[addr[3]] <= din[7:4]; end
                    3'd6: l_vscroll[addr[3]][7:0] <= din;
                    default: l_vscroll[addr[3]][9:8] <= din[1:0];
                endcase
            end
        end
        if (reset) begin
            test_mode <= 1'b0;
            cur_x <= 7'd0;   cur_y <= 5'd0;
            cur_on <= 1'b0;  cur_blink <= 1'b1;  cur_under <= 1'b0;
            raster <= 9'd0;  ien <= 4'd0;
            backdrop <= 8'd0;
            spr_ctrl <= 2'd0;
            // layer 1: the text screen (128 x 32 cells at $00000); layer 0: off
            l_config[1] <= 8'h01;  l_mapsize[1] <= 4'b0010;
            l_config[0] <= 8'h00;  l_mapsize[0] <= 4'b0000;
            l_mapbase[0] <= 8'd0;  l_mapbase[1] <= 8'd0;
            l_tilebase[0] <= 8'd0; l_tilebase[1] <= 8'd0;
            l_hscroll[0] <= 10'd0; l_hscroll[1] <= 10'd0;
            l_vscroll[0] <= 10'd0; l_vscroll[1] <= 10'd0;
            l_bmppal[0] <= 4'd0;   l_bmppal[1] <= 4'd0;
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
    // INC $D019 / ASL $D019 (C64 handlers acknowledge that way): the real 6502 first writes
    // back what it read, which clears every flag that was set; our CPU writes only the new
    // value (INC: $81 -> $82, bit 0 clear!), so a read-modify-write clears what was read too.
    always @(posedge clk) begin
        if (we && addr == 6'd25) isr <= isr & ~({din[3], din[2], 1'b0, din[0]} | (rmw ? isr : 4'd0));
        // $D02F ISRSET (Day 9, Mirage only): 1s SET flags. A player playing the VIC-II's part
        // for a C64 tune raises "raster" itself, on its own beat (SIDPLAY)
        if (we && addr == 6'd47) isr <= isr | {din[3], din[2], 1'b0, din[0]};
        if (raster_hit) isr[0] <= 1'b1;
        if (vsync_hit)  isr[3] <= 1'b1;
        if (vsync_hit && spr_meeting) isr[2] <= 1'b1;      // sprites met in the picture just finished
        if (reset)      isr <= 4'd0;
    end

    // ========================================================================
    // The two data ports
    // ========================================================================
    wire [16:0] p0_addr, p1_addr, p0_op_addr, p1_op_addr;
    wire [3:0]  p0_step, p1_step;
    wire [7:0]  p0_data, p1_data, p0_wdata, p1_wdata;
    wire        p0_want, p1_want, p0_we, p1_we;
    wire        p0_grant, p1_grant;
    wire        oq_space;                        // room to remember one more reader (below)
    wire        p0_done, p1_done;
    wire        p0_full, p1_full, p0_valid, p1_valid;
    wire [7:0]  rd_value;                        // the finished read's byte (for whichever port)

    video_port port0 (
        .clk (clk), .reset (reset),
        .wr_l (we && addr == 6'd0), .wr_m (we && addr == 6'd1), .wr_h (we && addr == 6'd2),
        .wr_data (we && addr == 6'd3), .rd_data (re && re_addr == 6'd3), .din (din),
        .addr (p0_addr), .step_code (p0_step), .data0 (p0_data),
        .want (p0_want), .op_we (p0_we), .op_addr (p0_op_addr), .op_wdata (p0_wdata),
        .grant (p0_grant), .rd_done (p0_done), .rd_value (rd_value),
        .full (p0_full), .valid (p0_valid)
    );

    video_port port1 (
        .clk (clk), .reset (reset),
        .wr_l (we && addr == 6'd4), .wr_m (we && addr == 6'd5), .wr_h (we && addr == 6'd6),
        .wr_data (we && addr == 6'd7), .rd_data (re && re_addr == 6'd7), .din (din),
        .addr (p1_addr), .step_code (p1_step), .data0 (p1_data),
        .want (p1_want), .op_we (p1_we), .op_addr (p1_op_addr), .op_wdata (p1_wdata),
        .grant (p1_grant), .rd_done (p1_done), .rd_value (rd_value),
        .full (p1_full), .valid (p1_valid)
    );

    // The operation chosen this clock (at most one port's: port 1, the kernel, first).
    // Inside the chip it is always done at once; in video memory, when the memory
    // is ready for it (and, for a read, there is room to remember who asked).
    wire        op_we       = p1_want ? p1_we : p0_we;
    wire [16:0] op_addr     = p1_want ? p1_op_addr : p0_op_addr;
    wire [7:0]  op_wdata    = p1_want ? p1_wdata : p0_wdata;
    wire        op_internal = (op_addr[16:13] == 4'hF);      // $1E000-$1FFFF: inside the chip
    wire        mem_ok      = vram_ready & ~reset;            // (nothing goes to video memory in reset)
    wire        op_go       = (p0_want | p1_want) & (op_internal | (mem_ok & (op_we | oq_space)));
    wire        op_valid    = op_go;                         // the operation is done this clock
    assign      p1_grant    = op_go & p1_want;
    assign      p0_grant    = op_go & ~p1_want;
    wire        op_font     = (op_addr[16:12] == 5'h1E);     // $1E000-$1EFFF
    wire        op_pal      = (op_addr[16:9]  == 8'hF8);     // $1F000-$1F1FF
    wire        op_spr      = (op_addr[16:9]  == 8'hFC);     // $1F800-$1F9FF

    // ========================================================================
    // Video memory: one port, shared by the CPU ports (first) and the layers
    // ========================================================================
    wire        l0_vreq, l1_vreq, l0_freq, l1_freq;
    wire [16:0] l0_vaddr, l1_vaddr;
    wire [11:0] l0_faddr, l1_faddr;
    wire        spr_vreq;
    wire [16:0] spr_vaddr;
    reg         turn;                                    // the layers take turns (the font too)
    always @(posedge clk) turn <= ~turn;
    reg  [1:0]  rot;                                     // video memory: the three take turns
    always @(posedge clk) rot <= (rot == 2'd2) ? 2'd0 : rot + 2'd1;

    // The CPU's ports go first. Then the layers and the sprites take turns: rot 0:
    // layer 1, layer 0, sprites; 1: layer 0, sprites, layer 1; 2: sprites, layer 1,
    // layer 0. (A fixed order would starve the last one.) Then the blitter: it gets
    // the clocks nobody else wants (the picture must never wait for it). The one
    // picked is what video memory sees; it is TAKEN (granted) only when the memory
    // is ready.
    wire        cpu_vram  = (p0_want | p1_want) & ~op_internal;   // the CPU wants video memory
    wire        free      = ~cpu_vram & oq_space;
    wire        l1_pick   = free & l1_vreq & ((rot == 2'd0) | ((rot == 2'd1) & ~l0_vreq & ~spr_vreq) | ((rot == 2'd2) & ~spr_vreq));
    wire        l0_pick   = free & l0_vreq & ((rot == 2'd1) | ((rot == 2'd2) & ~spr_vreq & ~l1_vreq) | ((rot == 2'd0) & ~l1_vreq));
    wire        spr_pick  = free & spr_vreq & ~l1_pick & ~l0_pick;
    wire        blt_pick  = ~cpu_vram & blt_vreq & (blt_vwe | oq_space) & ~l1_pick & ~l0_pick & ~spr_pick;   // (a write needs no queue room)
    wire        l1_vgrant = l1_pick & mem_ok;
    wire        l0_vgrant = l0_pick & mem_ok;
    wire        spr_vgrant = spr_pick & mem_ok;
    assign      blt_vgrant = blt_pick & mem_ok;
    assign      vram_req   = ((cpu_vram & (op_we | oq_space)) | l1_pick | l0_pick | spr_pick | blt_pick) & ~reset;
    assign      vram_we    = (cpu_vram & op_we) | (blt_pick & blt_vwe);
    assign      vram_addr  = cpu_vram ? op_addr : l1_pick ? l1_vaddr : l0_pick ? l0_vaddr : spr_pick ? spr_vaddr : blt_vaddr;
    assign      vram_wdata = cpu_vram ? op_wdata : blt_vdata;

    // Who asked: every read video memory takes goes into this queue; the answers
    // come back in the same order, so the front of the queue says whose byte it is.
    localparam [2:0] OWN_L0 = 3'd0, OWN_L1 = 3'd1, OWN_SPR = 3'd2, OWN_P0 = 3'd3, OWN_P1 = 3'd4, OWN_BLT = 3'd5;
    // The queue is NOT cleared by a reset: video memory still answers what it took
    // before. A reset notes how many answers are due (oq_drop) and drops them as
    // they come; the readers start afresh.
    reg  [2:0] oq [0:31];
    reg  [4:0] oq_wp, oq_rp;
    reg  [5:0] oq_cnt, oq_drop;
    initial begin oq_wp = 5'd0; oq_rp = 5'd0; oq_cnt = 6'd0; oq_drop = 6'd0; end
    assign     oq_space = (oq_cnt < 6'd31);
    wire       rd_taken = vram_req & vram_ready & ~vram_we;
    wire [2:0] owner_in = cpu_vram ? (p1_want ? OWN_P1 : OWN_P0) : l1_pick ? OWN_L1 : l0_pick ? OWN_L0 :
                          spr_pick ? OWN_SPR : OWN_BLT;
    wire [2:0] owner    = oq[oq_rp];
    always @(posedge clk) begin
        if (rd_taken) begin
            oq[oq_wp] <= owner_in;
            oq_wp <= oq_wp + 5'd1;
        end
        if (vram_rvalid) oq_rp <= oq_rp + 5'd1;
        oq_cnt <= oq_cnt + {5'd0, rd_taken} - {5'd0, vram_rvalid};
        if (reset)                           oq_drop <= oq_cnt - {5'd0, vram_rvalid};
        else if (vram_rvalid && oq_drop != 0) oq_drop <= oq_drop - 6'd1;
    end
    wire ans        = vram_rvalid & (oq_drop == 6'd0) & ~reset;   // an answer for a reader
    wire l0_vvalid  = ans & (owner == OWN_L0);
    wire l1_vvalid  = ans & (owner == OWN_L1);
    wire spr_vvalid = ans & (owner == OWN_SPR);
    assign blt_vrvalid = ans & (owner == OWN_BLT);

    // (The memory itself, vram.v, sits next to this chip on the motherboard.)

    // ========================================================================
    // Font and palette: small memories INSIDE the chip (block RAM), because the
    // picture needs them on every pixel. Two ports each: the picture reads one,
    // the CPU ports read/write the other.
    // The palette is ONE memory: 0000RRRR GGGGBBBB. The CPU writes the GGGGBBBB byte
    // and the RRRR nibble separately, which a block RAM does with its "byte lanes".
    // (It used to be two memories: two block RAMs instead of one. Until Day 8 red
    // started at bit 9, for the open-source tools' 9-bit lanes; Gowin's tools
    // mis-built that layout, and they build the board now.)
    // no_rw_check: the CPU's port reads and writes the same address, and in Verilog
    // a read during a write sees the OLD value. This chip's dual-port block RAMs
    // can't do that, so the tools would build a second copy for it. We never use
    // the read result of a write: "don't care" saves the copy.
    // ========================================================================
    (* no_rw_check *) reg [7:0]  font_mem [0:4095];
    (* no_rw_check *) reg [15:0] pal      [0:255];  // 0000RRRR GGGGBBBB (the CPU sees GGGGBBBB, then 0000RRRR)

    initial begin
        $readmemh(FONT_FILE, font_mem);
        $readmemh(PAL_FILE, pal);
    end

    wire       int_go = op_valid & op_internal;
    reg  [7:0]  font_cpu_q, font_q;
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [15:0] pal_cpu_q;           // (bits 15..12 are always 0)
    /* verilator lint_on UNUSEDSIGNAL */
    reg        int_rd_valid;     // an internal read finishes this clock ...
    reg        int_rd_p1;        // ... for port 1 (else port 0)
    reg  [2:0] int_kind;         // 0 font, 1 palette low byte, 2 palette high byte, 3 nothing, 4 sprites
    wire [7:0] spr_cpu_q;

    always @(posedge clk) begin
        if (int_go & op_we & op_font) font_mem[op_addr[11:0]] <= op_wdata;
        else                          font_cpu_q <= font_mem[op_addr[11:0]];   // (no read on a write: see ram.v)
    end
    // The other port: the layers in TEXT mode, taking turns
    wire l1_fgrant = l1_freq & (~l0_freq | turn);
    wire l0_fgrant = l0_freq & ~l1_fgrant;
    always @(posedge clk) font_q <= font_mem[l1_fgrant ? l1_faddr : l0_faddr];
    always @(posedge clk) begin
        if (int_go & op_we & op_pal & ~op_addr[0]) pal[op_addr[8:1]][7:0]  <= op_wdata;
        if (int_go & op_we & op_pal &  op_addr[0]) pal[op_addr[8:1]][15:8] <= {4'd0, op_wdata[3:0]};
        if (!(int_go & op_we & op_pal)) pal_cpu_q <= pal[op_addr[8:1]];   // (no read on a write: see ram.v)
    end
    always @(posedge clk) begin
        if (reset) int_rd_valid <= 1'b0;
        else       int_rd_valid <= int_go & ~op_we;
        int_rd_p1 <= p1_grant;
        int_kind  <= op_font ? 3'd0 : (op_pal & ~op_addr[0]) ? 3'd1 : op_pal ? 3'd2 : op_spr ? 3'd4 : 3'd3;
    end

    wire [7:0] int_value = (int_kind == 3'd0) ? font_cpu_q :
                           (int_kind == 3'd1) ? pal_cpu_q[7:0] :
                           (int_kind == 3'd2) ? {4'd0, pal_cpu_q[11:8]} :
                           (int_kind == 3'd4) ? spr_cpu_q : 8'd0;
    assign rd_value = int_rd_valid ? int_value : vram_rdata;
    assign p0_done  = (int_rd_valid & ~int_rd_p1) | (ans & owner == OWN_P0);
    assign p1_done  = (int_rd_valid &  int_rd_p1) | (ans & owner == OWN_P1);

    // ---- The CPU waits (like a read from the banked RAM, xmem.v): a DATA read
    // whose byte hasn't arrived yet, or a write when two are already waiting,
    // ends normally; then the CPU's NEXT cycle waits until the port is ready, and
    // a read's byte is put where the CPU will take it (dout) as it arrives.
    reg  p0_rdwait, p1_rdwait;
    assign hold = p0_rdwait | p1_rdwait | p0_full | p1_full;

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
                6'd8:  dout <= {test_mode, 6'd0, l_config[1][4]};
                6'd9:  dout <= {3'd0, l_vscroll[1][8:4]};
                6'd10: dout <= {1'b0, cur_x};
                6'd11: dout <= {3'd0, cur_y};
                6'd12: dout <= {5'd0, cur_under, cur_blink, cur_on};
                6'd13: dout <= {4'd0, l_mapbase[1][7:4]};
                6'd14: dout <= frame_count;
                6'd15: dout <= beam_y[7:0];
                6'd16: dout <= {6'd0, beam_y[9:8]};
                6'd17: dout <= {beam_y[8], 7'd0};
                6'd18: dout <= beam_y[7:0];
                6'd25: dout <= {irq, 3'd0, isr};
                6'd26: dout <= {4'd0, ien};
                6'd30: dout <= {4'd0, spr_coll};
                6'd32: dout <= backdrop;
                6'd33: dout <= {6'd0, spr_ctrl};
                6'd34: dout <= late_count;
                6'd48, 6'd56: dout <= l_config[addr[3]];
                6'd49, 6'd57: dout <= {4'd0, l_mapsize[addr[3]]};
                6'd50, 6'd58: dout <= l_mapbase[addr[3]];
                6'd51, 6'd59: dout <= l_tilebase[addr[3]];
                6'd52, 6'd60: dout <= l_hscroll[addr[3]][7:0];
                6'd53, 6'd61: dout <= {l_bmppal[addr[3]], 2'd0, l_hscroll[addr[3]][9:8]};
                6'd54, 6'd62: dout <= l_vscroll[addr[3]][7:0];
                6'd55, 6'd63: dout <= {6'd0, l_vscroll[addr[3]][9:8]};
                default: dout <= 8'd0;
            endcase
        end
        // a DATA read whose byte wasn't there yet: wait for it (see `hold`)
        if (en && rd && addr == 6'd3 && !p0_valid) p0_rdwait <= 1'b1;
        if (en && rd && addr == 6'd7 && !p1_valid) p1_rdwait <= 1'b1;
        if (p0_rdwait && p0_valid) begin dout <= p0_data; p0_rdwait <= 1'b0; end
        if (p1_rdwait && p1_valid) begin dout <= p1_data; p1_rdwait <= 1'b0; end
        if (reset) begin p0_rdwait <= 1'b0; p1_rdwait <= 1'b0; end
    end

    // ========================================================================
    // The two layers: each draws the NEXT line into its line buffer (layer.v)
    // ========================================================================
    wire       start      = (beam_x == 10'd0) && (next_line < 10'd480);
    wire       show_go    = (beam_x == 10'd0) && (beam_y < 10'd480);   // a visible line begins
    wire       l0_show, l1_show, l0_late, l1_late;
    wire       cursor_vis = cur_on && (!cur_blink || frame_count[4]);  // blink: 16 frames on, 16 off
    wire [7:0] l0_q, l1_q;

    layer #(.ENABLE(HAS_LAYER0)) layer0 (
        .clk (clk), .reset (reset),
        .config_r (l_config[0]), .mapsize (l_mapsize[0]), .mapbase (l_mapbase[0]), .tilebase (l_tilebase[0]),
        .hscroll (l_hscroll[0]), .vscroll (l_vscroll[0]), .bmp_pal (l_bmppal[0]),
        .cursor_on (1'b0), .cur_x (cur_x), .cur_y (cur_y), .cur_under (cur_under),
        .start (start), .line (next_line[8:0]), .show_go (show_go), .show_buf (l0_show), .late (l0_late),
        .vreq (l0_vreq), .vaddr (l0_vaddr), .vgrant (l0_vgrant), .vvalid (l0_vvalid), .vdata (vram_rdata),
        .freq (l0_freq), .faddr (l0_faddr), .fgrant (l0_fgrant), .fdata (font_q),
        .rd_addr ({l0_show, l_config[0][4] ? {1'b0, beam_x[9:1]} : beam_x}), .rd_q (l0_q)
    );

    layer layer1 (
        .clk (clk), .reset (reset),
        .config_r (l_config[1]), .mapsize (l_mapsize[1]), .mapbase (l_mapbase[1]), .tilebase (l_tilebase[1]),
        .hscroll (l_hscroll[1]), .vscroll (l_vscroll[1]), .bmp_pal (l_bmppal[1]),
        .cursor_on (cursor_vis), .cur_x (cur_x), .cur_y (cur_y), .cur_under (cur_under),
        .start (start), .line (next_line[8:0]), .show_go (show_go), .show_buf (l1_show), .late (l1_late),
        .vreq (l1_vreq), .vaddr (l1_vaddr), .vgrant (l1_vgrant), .vvalid (l1_vvalid), .vdata (vram_rdata),
        .freq (l1_freq), .faddr (l1_faddr), .fgrant (l1_fgrant), .fdata (font_q),
        .rd_addr ({l1_show, l_config[1][4] ? {1'b0, beam_x[9:1]} : beam_x}), .rd_q (l1_q)
    );

    // LATE ($D022): how many lines a layer hadn't finished when they were due
    // (it counts up to 255; writing clears it; a reset does NOT, so it can be
    // read after one). With video memory in the SDRAM, the way to see on the
    // board whether a mode asks more of it than it gives.
    initial late_count = 8'd0;
    always @(posedge clk) begin
        if (we && addr == 6'd34)                            late_count <= 8'd0;
        else if ((l0_late | l1_late) && late_count != 8'hFF) late_count <= late_count + 8'd1;
    end

    // ========================================================================
    // The sprites: also one line ahead, into their own line buffer (sprites.v)
    // ========================================================================
    wire [9:0] spr_q;

    // Sprites with pixels doubled (320x240): each sprite line is shown on TWO
    // screen lines, so it is drawn once, with two lines' time: pair k+1 while
    // pair k is shown (from the other buffer, cleared on its second line). (Drawn
    // for each screen line, a pair's first line had to share video memory with the
    // layers and the second didn't: on the board, with the SDRAM, the higher-
    // numbered sprites came out on every other line only.)
    wire       spr_dbl   = spr_ctrl[1];
    wire [8:0] spr_pair  = next_line[0] ? next_line[9:1] + 9'd1 : 9'd0;   // the pair to draw
    wire       spr_start = spr_dbl ? (start && (next_line[0] || next_line == 10'd0) && spr_pair < 9'd240) : start;
    wire [8:0] spr_line  = spr_dbl ? {spr_pair[7:0], 1'b0} : next_line[8:0];
    wire       spr_sbuf  = spr_dbl ? spr_pair[0] : next_line[0];
    wire       spr_dbuf  = spr_dbl ? beam_y[1] : beam_y[0];

    sprites #(.ENABLE(HAS_SPRITES)) sprites (
        .clk (clk), .reset (reset),
        .enable (spr_ctrl[0]), .double (spr_ctrl[1]),
        .start (spr_start), .line (spr_line), .sbuf (spr_sbuf),
        .cpu_en (int_go & op_spr), .cpu_we (int_go & op_we & op_spr), .cpu_addr (op_addr[8:0]), .cpu_wdata (op_wdata), .cpu_rdata (spr_cpu_q),
        .vreq (spr_vreq), .vaddr (spr_vaddr), .vgrant (spr_vgrant), .vvalid (spr_vvalid), .vdata (vram_rdata),
        .disp_buf (spr_dbuf), .disp_x (spr_ctrl[1] ? {1'b0, beam_x[9:1]} : beam_x),
        .disp_clear (active && (!spr_ctrl[1] || (beam_x[0] && beam_y[0]))), .disp_q (spr_q),
        .frame_end (vsync_hit), .collided (spr_coll), .meeting (spr_meeting)
    );

    // ========================================================================
    // The picture pipeline: 3 stages, one pixel per clock
    // ========================================================================
    wire [3:0] pat_r, pat_g, pat_b;

    test_pattern pattern (
        .clk   (clk),
        .en    (test_mode),
        .x     (beam_x),
        .y     (beam_y),
        .frame (frame_count),
        .sel   (sw),
        .r     (pat_r),
        .g     (pat_g),
        .b     (pat_b)
    );

    // Stage 1: the layers read their line buffers (above), the test pattern its color
    // (pat_*: registered inside it); the beam's signals wait with them
    reg        s1_act, s1_hs, s1_vs;
    always @(posedge clk) begin
        s1_act <= active;
        s1_hs  <= hs_n;
        s1_vs  <= vs_n;
    end

    // Stage 2: the front layer's pixel, unless it is 0 (transparent) -> palette
    // Front to back: sprites with Z 3, layer 1, sprites Z 2, layer 0, sprites Z 1, the backdrop
    wire [7:0] p1 = (l_config[1][1:0] != 2'd0) ? l1_q : 8'd0;
    wire [7:0] p0 = (HAS_LAYER0 && l_config[0][1:0] != 2'd0) ? l0_q : 8'd0;
    wire [1:0] sz = (HAS_SPRITES && spr_ctrl[0]) ? spr_q[9:8] : 2'd0;
    wire [7:0] ps = spr_q[7:0];
    wire [7:0] color_idx = (sz == 2'd3) ? ps : (p1 != 8'd0) ? p1 : (sz == 2'd2) ? ps :
                           (p0 != 8'd0) ? p0 : (sz == 2'd1) ? ps : backdrop;
    reg [7:0]  s2_gb;
    reg [3:0]  s2_r;
    reg        s2_act, s2_hs, s2_vs;
    reg [11:0] s2_pat;
    always @(posedge clk) begin
        {s2_r, s2_gb} <= {pal[color_idx][11:8], pal[color_idx][7:0]};
        s2_act <= s1_act;
        s2_hs  <= s1_hs;
        s2_vs  <= s1_vs;
        s2_pat <= {pat_r, pat_g, pat_b};
    end

    // Stage 3: to the pins (registered: no glitches leave the chip). Black
    // outside the visible area, as a monitor expects.
    always @(posedge clk) begin
        hsync_n <= s2_hs;
        vsync_n <= s2_vs;
        de      <= s2_act;
        if (!s2_act)        {r, g, b} <= 12'h000;
        else if (test_mode) {r, g, b} <= s2_pat;
        else                {r, g, b} <= {s2_r, s2_gb};
    end

endmodule

`default_nettype wire

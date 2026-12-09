// ============================================================================
// Mirage 64 — blitter.v: the blitter at $D800 (Phase 17, stage 1)
// ============================================================================
// A blitter draws into video memory by itself while the CPU goes on with its
// work. The CPU describes a job in the registers below and writes GO; the
// blitter does the rest, a byte a clock when video memory has time for it.
// (The name comes from "bit block transfer"; the Amiga's made it famous.)
//
// A job is a rectangle of WIDTH x HEIGHT bytes:
//
//     for each of HEIGHT rows:
//         for each of WIDTH bytes:
//             video memory[d] = (FILL: VALUE, COPY: main RAM[s >> 8])
//             d += DSTEP          s += SSTEP        (along the row)
//         next row: d = row start + DROW,  s = row start + SROW
//
// The destination steps by any amount: DSTEP 1 walks across a row of a picture,
// 160 (or 320) walks DOWN a column. The source is an address with an 8-bit
// fraction ("16.8 fixed point"), so its step may be 1, or 0.37, or 2.5: the
// same job then shrinks or stretches what it copies. One engine does a fill, a
// copy, a mirror image (negative steps), a texture column stretched to a wall's
// height (MAZE3D) and a stretched or shrunk rectangle (a zoomed sprite).
//
// The source is the main RAM (all 64 KB of it, also under the ROMs), read
// through the block RAMs' second port: the CPU never waits for the blitter, and
// graphics need no copying into the video chip first. A byte is just a byte: one
// pixel at 8 bits per pixel, or two at 4 (the program decides what it means).
//
// Registers ($D800 + n; keep their values: a program changes only what differs):
//   0-2   DST     destination, video memory address (17 bits: bit 0 of reg 2 = bit 16)
//   3-4   DSTEP   added to the destination after each byte (signed 16 bits)
//   5-6   DROW    added to the row's start for the next row (signed 16 bits)
//   7-9   SRC     source, main RAM address x 256 (reg 7: the fraction, 8-9: the address)
//   10-12 SSTEP   added to the source after each byte (signed: 16.8, reg 12 bit 7 the sign)
//   13-15 SROW    added to the row's start for the next row (signed 16.8)
//   16-17 WIDTH   bytes in a row (0 = no job)
//   18-19 HEIGHT  rows (0 = no job)
//   20    VALUE   FILL: the byte; COPY with TRANS: the byte that is NOT written
//   21    MODE    bit 0: 0 FILL, 1 COPY; bit 1 TRANS (COPY: skip bytes equal to VALUE)
//   22    W: GO (any value): start the job. If the blitter is still busy with the
//            last one, the CPU waits until it can start (nothing is lost).
//         R: STATUS: bit 7 = busy (a job is running or its last bytes are on
//            their way), bit 6 = a GO is waiting
//   (23-31 read 0; the page $D800-$D8FF repeats these 32)
// The job takes a copy of the registers when it starts: the CPU can set up the
// next one while this one runs.
//
// Video memory: the blitter asks last, after the CPU's data ports, the layers
// and the sprites (video.v); it only ever writes. It doesn't reach the chip's
// internal memories (font, palette, sprite attributes at $1E000 and up): its
// writes there go to video memory, under them.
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
    // Video memory, through the video chip: writes only
    output wire        vreq,
    output wire [16:0] vaddr,
    output wire [7:0]  vdata,
    input  wire        vgrant           // our write was taken on this clock
);
    // ---- The registers -----------------------------------------------------------
    reg [16:0] r_dst;
    reg [15:0] r_dstep, r_drow, r_width, r_height;
    reg [23:0] r_src, r_sstep, r_srow;
    reg [7:0]  r_value;
    reg [1:0]  r_mode;
    reg        pend;                    // a GO is waiting for the running job to end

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
            5'd21: r_mode          <= din[1:0];
            default: ;
        endcase
        if (reset) begin
            r_dst <= 17'd0;   r_dstep <= 16'd1;  r_drow <= 16'd0;
            r_src <= 24'd0;   r_sstep <= 24'h000100;  r_srow <= 24'd0;
            r_width <= 16'd0; r_height <= 16'd0; r_value <= 8'd0; r_mode <= 2'd0;
        end
    end

    // ---- The job: its own copy of the registers, and where it is ------------------
    reg        run;                     // bytes still to issue
    reg [16:0] d, d_row;
    reg [23:0] s, s_row;
    reg [15:0] x_left, y_left;          // bytes left in this row (counting the current one), rows left
    reg [15:0] j_dstep, j_drow, j_width;
    reg [23:0] j_sstep, j_srow;
    reg [7:0]  j_value;
    reg        j_copy, j_trans;

    // The way to video memory: a small queue of {address, byte}, written in order
    reg [24:0] q [0:3];
    reg [1:0]  q_wp, q_rp;
    reg [2:0]  q_cnt;
    reg        rd_on;                   // a main RAM byte arrives this clock ...
    reg [16:0] rd_dst;                  // ... for this address

    wire busy  = run | rd_on | (q_cnt != 3'd0);
    // Issue a byte when the queue has room for it (and for one already on its way)
    wire issue = ENABLE && run && (q_cnt + {2'd0, rd_on} < 3'd3);
    assign ram_en   = issue & j_copy;
    assign ram_addr = s[23:8];

    // the byte to queue this clock: a fill's VALUE now, or a copy's byte from RAM
    wire       push_fill = issue & ~j_copy;
    wire       push_copy = rd_on & ~(j_trans & (ram_data == j_value));
    wire       push      = push_fill | push_copy;
    wire [24:0] push_e   = push_copy ? {rd_dst, ram_data} : {d, j_value};
    wire       pop       = vgrant;

    assign vreq  = ENABLE && (q_cnt != 3'd0);
    assign vaddr = q[q_rp][24:8];
    assign vdata = q[q_rp][7:0];

    wire start = ENABLE && (go | pend) && !run && (r_width != 16'd0) && (r_height != 16'd0);
    always @(posedge clk) begin
        // a GO while a job is still issuing waits (and holds the CPU)
        if (go && run) pend <= 1'b1;
        else if (!run) pend <= 1'b0;

        rd_on <= ram_en;
        if (ram_en) rd_dst <= d;

        if (push) begin
            q[q_wp] <= push_e;
            q_wp    <= q_wp + 2'd1;
        end
        if (pop) q_rp <= q_rp + 2'd1;
        q_cnt <= q_cnt + {2'd0, push} - {2'd0, pop};

        if (start) begin
            run     <= 1'b1;
            d       <= r_dst;    d_row <= r_dst;
            s       <= r_src;    s_row <= r_src;
            x_left  <= r_width;  y_left <= r_height;
            j_dstep <= r_dstep;  j_drow <= r_drow;  j_width <= r_width;
            j_sstep <= r_sstep;  j_srow <= r_srow;
            j_value <= r_value;  j_copy <= r_mode[0];  j_trans <= r_mode[1];
        end else if (issue) begin
            if (x_left != 16'd1) begin                  // along the row
                x_left <= x_left - 16'd1;
                d      <= d + {{1{j_dstep[15]}}, j_dstep};
                s      <= s + j_sstep;
            end else if (y_left != 16'd1) begin         // the next row
                y_left <= y_left - 16'd1;
                x_left <= j_width;
                d      <= d_row + {{1{j_drow[15]}}, j_drow};
                d_row  <= d_row + {{1{j_drow[15]}}, j_drow};
                s      <= s_row + j_srow;
                s_row  <= s_row + j_srow;
            end else begin
                run <= 1'b0;                            // the last byte is issued
            end
        end

        if (reset) begin
            run <= 1'b0; pend <= 1'b0; rd_on <= 1'b0;
            q_wp <= 2'd0; q_rp <= 2'd0; q_cnt <= 3'd0;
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
            5'd21: dout <= {6'd0, r_mode};
            5'd22: dout <= {busy, pend, 6'd0};
            default: dout <= 8'd0;
        endcase
    end

endmodule

`default_nettype wire

// ============================================================================
// Mirage 64 — video_port.v: one ADDR/DATA port into video memory
// ============================================================================
// The video chip has two of these (like VERA): port 0 for programs, port 1
// for the kernel's screen driver, so printing never moves a program's address.
//
// A port holds a 17-bit address, a step size, and the byte at that address,
// fetched AHEAD of time (data0), so a CPU read of DATA is answered at once even
// though video memory is slow to start a read. Every access is queued as a
// "pending" operation which the chip carries out when this port is granted the
// memory (`grant`); a write goes before the fetch-ahead of the next address.
//
// Video memory may be slow to take a request and slower to answer (SDRAM on the
// board: vram.v). So writes wait in a queue of two, and the port tells the chip
// when the CPU must wait (video.v holds it, as the banked RAM does):
//   full   a second write is waiting: the CPU's next cycle waits for room
//   valid  data0 is the byte at addr; a DATA read before that waits for it
// ============================================================================

`default_nettype none

module video_port (
    input  wire        clk,
    input  wire        reset,

    // ---- From the CPU (strobes are already gated by the CPU clock enable)
    input  wire        wr_l,      // write ADDR_L
    input  wire        wr_m,      // write ADDR_M
    input  wire        wr_h,      // write ADDR_H: bit 0 = address bit 16, bits 7..4 = step code
    input  wire        wr_data,   // write DATA: store din at addr, then addr += step
    input  wire        rd_data,   // a read of DATA was committed: addr += step
    input  wire [7:0]  din,

    output reg  [16:0] addr,
    output reg  [3:0]  step_code,
    output reg  [7:0]  data0,     // the byte at addr (what a DATA read returns)

    // ---- To the chip's memory arbiter
    output wire        want,      // has an operation to do
    output wire        op_we,
    output wire [16:0] op_addr,
    output reg  [7:0]  op_wdata,
    input  wire        grant,     // the operation is being done on this clock
    input  wire        rd_done,   // a read of ours finished: rd_value is valid
    input  wire [7:0]  rd_value,
    output wire        full,      // two writes are waiting: the CPU must wait
    output wire        valid      // data0 holds the byte at addr
);

    function [16:0] step_value(input [3:0] code);
        case (code)
            4'd0:  step_value = 17'd0;    4'd1:  step_value = 17'd1;
            4'd2:  step_value = 17'd2;    4'd3:  step_value = 17'd4;
            4'd4:  step_value = 17'd8;    4'd5:  step_value = 17'd16;
            4'd6:  step_value = 17'd32;   4'd7:  step_value = 17'd64;
            4'd8:  step_value = 17'd128;  4'd9:  step_value = 17'd256;
            4'd10: step_value = 17'd512;  4'd11: step_value = 17'd40;
            4'd12: step_value = 17'd80;   4'd13: step_value = 17'd160;
            4'd14: step_value = 17'd320;  default: step_value = 17'd640;
        endcase
    endfunction

    reg        pend_wr;           // a write is waiting (the older one, if two)
    reg [16:0] wr_addr;
    reg        pend_wr2;          // a second write is waiting behind it
    reg [16:0] wr_addr2;
    reg [7:0]  wdata2;
    reg        pend_rd;           // data0 must be (re)fetched from addr
    reg        rd_inflight;       // a fetch-ahead read is on its way

    assign want    = pend_wr | (pend_rd & ~rd_inflight);
    assign op_we   = pend_wr;
    assign op_addr = pend_wr ? wr_addr : addr;
    assign full    = pend_wr2;
    assign valid   = ~pend_rd & ~rd_inflight;
    wire   wr_done = grant & pend_wr;       // the front write goes out on this clock

    always @(posedge clk) begin
        if (reset) begin
            addr <= 17'd0;
            step_code <= 4'd0;
            data0 <= 8'd0;
            pend_wr <= 1'b0;
            pend_wr2 <= 1'b0;
            pend_rd <= 1'b1;
            rd_inflight <= 1'b0;
            wr_addr <= 17'd0;
            wr_addr2 <= 17'd0;
            wdata2 <= 8'd0;
            op_wdata <= 8'd0;
        end else begin
            // 1. Our fetch-ahead read came back. Keep it, unless the address
            //    changed meanwhile (then pend_rd is set again: fetch again).
            if (rd_done) begin
                rd_inflight <= 1'b0;
                if (!pend_rd) data0 <= rd_value;
            end

            // 2. The chip carries out our operation on this clock.
            if (grant) begin
                if (pend_wr) begin
                    pend_wr  <= pend_wr2;           // the second write moves to the front
                    pend_wr2 <= 1'b0;
                    wr_addr  <= wr_addr2;
                    op_wdata <= wdata2;
                end else begin
                    pend_rd <= 1'b0;
                    rd_inflight <= 1'b1;
                end
            end

            // 3. The CPU (later assignments win if both happen on one clock).
            if (wr_l) begin addr[7:0]  <= din; pend_rd <= 1'b1; end
            if (wr_m) begin addr[15:8] <= din; pend_rd <= 1'b1; end
            if (wr_h) begin addr[16] <= din[0]; step_code <= din[7:4]; pend_rd <= 1'b1; end
            if (wr_data) begin
                if (!pend_wr || (wr_done && !pend_wr2)) begin
                    // the front is free (or leaving with nobody behind): straight there
                    pend_wr  <= 1'b1;
                    wr_addr  <= addr;
                    op_wdata <= din;
                end else begin
                    // behind the waiting one (the CPU waits until there is room again;
                    // if the front is leaving now, the one behind it moved up above)
                    pend_wr2 <= 1'b1;
                    wr_addr2 <= addr;
                    wdata2   <= din;
                end
                addr     <= addr + step_value(step_code);
                pend_rd  <= 1'b1;
            end
            if (rd_data) begin
                addr    <= addr + step_value(step_code);
                pend_rd <= 1'b1;
            end
        end
    end

endmodule

`default_nettype wire

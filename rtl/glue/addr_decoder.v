// ============================================================================
// Mirage 64 — addr_decoder.v: "who answers this address?"
// ============================================================================
// Every computer has one: it looks at the address bus and selects exactly one
// chip. On a breadboard 6502 it's a 74HC138 and some gates; the C64 put all of
// its decoding into one custom chip, the PLA. Ours:
//
//   $0000-$9FFF  RAM          $D000-$D0FF  video chip
//   $A000-$BFFF  BASIC ROM    $D100-$D1FF  UART
//     (or RAM / banked RAM)
//   $C000-$CFFF  RAM          $D200-$D2FF  keyboard controller
//   $E000-$FFFF  kernel ROM   $D400-$D4FF  sound chip (SID)
//                             $D500-$D5FF  SPI (SD card)
//                             $D600-$D6FF  sysctl
//                             $D700-$D7FF  gamepads
//                             $D300-$D3FF  math unit (multiply, divide)
//                             $D800-$D8FF  blitter
//                             $DC00-$DCFF  timer (like the C64's CIA)
//
// Phase 9: either ROM can be switched off (sysctl's BANK register, like the
// C64's $01): then RAM answers there instead. A C64 tune that lives at $A000
// or $E000 needs it, and so will Zork.
// Phase 11: the RAM under the BASIC ROM ($A000-$BFFF) is a window: RAMBANK 0
// is the ordinary RAM, 1..255 the banked RAM (on the memory module: xmem.v). Writes there go
// to the selected bank; reads see it when the BASIC ROM is off.
//
// Outputs:
//   *_we   write strobes: "write the data bus into you NOW" (only on a clock
//          where the CPU advances). Writes to the ROM areas land in the RAM
//          underneath, C64-style, so RAM takes every write outside $Dxxx.
//   src    which chip answers a READ (the data selector, data_mux.v, uses it)
//   *_re   read commits (see below); re_addr = the register being committed
//
// ---- Reads with side effects, and the 6502's "dummy reads" ----------------
// Some registers change when READ: the UART's DATA removes the byte, the
// video chip's DATA steps its address on. The NMOS 6502 has a famous quirk:
// indexed stores like STA ($11),Y (BASIC's POKE) first READ the target
// address, then write it. That throw-away read would remove a byte / step
// the address. (The later WDC 65C02 CPU fixed this in the CPU.)
//
// Our fix on the motherboard: a read's side effect is COMMITTED one CPU
// cycle later, and cancelled if that next cycle writes the same address —
// the dummy-read-then-write pattern. The data itself is returned at once, as
// always; only the side effect waits.
// ============================================================================

`default_nettype none

module addr_decoder (
    input  wire        clk,
    input  wire        reset,
    input  wire        ce,          // the CPU advances on this clock
    input  wire [15:0] addr,        // address bus
    input  wire        we,          // the CPU is writing

    output wire        ram_we,
    output wire        video_we,
    output wire        uart_we,
    output wire        kbd_we,
    output wire        sysctl_we,
    output wire        spi_we,
    output wire        sid_we,
    output wire        timer_we,
    output wire        cia2_we,     // the second timer chip, $DD00 (on NMI)
    output wire        port_we,     // a write to $0001: the 6510 port (Day 9, sysctl BANK bit 6)
    output wire        math_we,
    output wire        math_rd,     // this CPU cycle reads the math unit (a result may make it wait)
    output wire        blit_we,
    output wire        banked_sel,  // this CPU cycle uses the banked RAM (the window, RAMBANK != 0:
                                    //   a write, or a read with the BASIC ROM off): xmem.v
    input  wire [7:0]  ram_bank,    // RAMBANK: != 0: the window shows the banked RAM
    input  wire        basic_off,   // sysctl BANK: RAM instead of the BASIC ROM ...
    input  wire        kernal_off,  // ... instead of the kernel ROM

    output reg  [3:0]  src,         // who answers a read (codes: data_mux.v)

    output wire        video_re,    // commit a read of video register re_addr
    output wire        video_rd,    // this CPU cycle reads the video chip (its data ports may make it wait)
    output wire        rmw_write,   // (Day 9) this write follows a read of the same address: INC, ASL ...
    output wire        uart_re,     // commit a read of UART register re_addr
    output wire        timer_re,    // commit a read of timer register re_addr
    output wire        cia2_re,     // ... of the second timer chip's
    output wire [5:0]  re_addr      // ... of this register (address bits 5..0)
);

    // ---- Chip selects -------------------------------------------------------
    wire sel_rom    = (addr[15:13] == 3'b111) & ~kernal_off;   // $E000-$FFFF
    wire in_window  = (addr[15:13] == 3'b101);                 // $A000-$BFFF
    wire bank_sel   = (ram_bank != 8'd0);
    wire sel_basic  = in_window & ~basic_off;
    wire sel_banked = in_window & basic_off & bank_sel;       // reads: the banked RAM
    wire sel_io     = (addr[15:12] == 4'hD);       // $D000-$DFFF
    wire sel_video  = (addr[15:8]  == 8'hD0);      // $D000-$D0FF
    wire sel_uart   = (addr[15:8]  == 8'hD1);      // $D100-$D1FF
    wire sel_kbd    = (addr[15:8]  == 8'hD2);      // $D200-$D2FF
    wire sel_sid    = (addr[15:8]  == 8'hD4);      // $D400-$D4FF
    wire sel_spi    = (addr[15:8]  == 8'hD5);      // $D500-$D5FF
    wire sel_timer  = (addr[15:8]  == 8'hDC);      // $DC00-$DCFF
    wire sel_cia2   = (addr[15:8]  == 8'hDD);      // $DD00-$DDFF (Day 9)
    wire sel_sysctl = (addr[15:8]  == 8'hD6);      // $D600-$D6FF
    wire sel_pad    = (addr[15:8]  == 8'hD7);      // $D700-$D7FF
    wire sel_math   = (addr[15:8]  == 8'hD3);      // $D300-$D3FF
    wire sel_blit   = (addr[15:8]  == 8'hD8);      // $D800-$D8FF

    // ---- Write strobes: a write happens at the END of a CPU cycle -----------
    wire bus_write = we & ce;
    assign ram_we    = bus_write & ~sel_io & ~(in_window & bank_sel);
    assign banked_sel = in_window & bank_sel & (we | basic_off);   // (xmem acts on it at the clock enable)
    assign video_we  = bus_write & sel_video;
    assign uart_we   = bus_write & sel_uart;
    assign kbd_we    = bus_write & sel_kbd;
    assign sysctl_we = bus_write & sel_sysctl;
    assign spi_we    = bus_write & sel_spi;
    assign sid_we    = bus_write & sel_sid;
    assign timer_we  = bus_write & sel_timer;
    assign cia2_we   = bus_write & sel_cia2;
    assign port_we   = bus_write & (addr == 16'h0001);
    assign math_we   = bus_write & sel_math;
    assign math_rd   = ~we & sel_math;
    assign blit_we   = bus_write & sel_blit;

    // ---- Who answers a read -------------------------------------------------
    // (The same codes as data_mux.v's inputs.)
    localparam [3:0] SRC_RAM = 4'd0, SRC_ROM = 4'd1, SRC_SYS = 4'd2, SRC_UART = 4'd3, SRC_BASIC = 4'd4,
                     SRC_VIDEO = 4'd5, SRC_KBD = 4'd6, SRC_NONE = 4'd7, SRC_SPI = 4'd8,
                     SRC_SID = 4'd9, SRC_TIMER = 4'd10, SRC_PAD = 4'd11, SRC_BANKED = 4'd12, SRC_MATH = 4'd13,
                     SRC_BLIT = 4'd14, SRC_CIA2 = 4'd15;
    always @(*) begin
        if      (sel_rom)    src = SRC_ROM;
        else if (sel_basic)  src = SRC_BASIC;
        else if (sel_banked) src = SRC_BANKED;
        else if (sel_sysctl) src = SRC_SYS;
        else if (sel_uart)   src = SRC_UART;
        else if (sel_video)  src = SRC_VIDEO;
        else if (sel_kbd)    src = SRC_KBD;
        else if (sel_spi)    src = SRC_SPI;
        else if (sel_sid)    src = SRC_SID;
        else if (sel_timer)  src = SRC_TIMER;
        else if (sel_pad)    src = SRC_PAD;
        else if (sel_math)   src = SRC_MATH;
        else if (sel_blit)   src = SRC_BLIT;
        else if (sel_cia2)   src = SRC_CIA2;
        else if (sel_io)     src = SRC_NONE;       // unused I/O addresses
        else                 src = SRC_RAM;
    end

    // ---- Read commits (dummy-read protection) -------------------------------
    reg        rd_pending;                         // last CPU cycle read a side-effect register
    reg [15:0] pend_addr;                          // ... at this address
    wire side_effect_read = ~we & (sel_uart | sel_video | sel_timer | sel_cia2);

    always @(posedge clk) begin
        if (reset)    rd_pending <= 1'b0;
        else if (ce) begin
            rd_pending <= side_effect_read;
            pend_addr  <= addr;
        end
    end

    wire read_commit = ce & rd_pending & ~(we & (addr == pend_addr));
    // A read-modify-write instruction (INC $D019): the real 6502 writes TWICE, the old value
    // and then the new one; C64 programs count on the first write (it acknowledges what was
    // read). Our CPU core writes once, the new value: the chips are told, and do both.
    assign rmw_write = ce & rd_pending & we & (addr == pend_addr);
    assign uart_re  = read_commit & (pend_addr[15:8] == 8'hD1);
    assign video_re = read_commit & (pend_addr[15:8] == 8'hD0);
    assign video_rd = ~we & sel_video;
    assign timer_re = read_commit & (pend_addr[15:8] == 8'hDC);
    assign cia2_re  = read_commit & (pend_addr[15:8] == 8'hDD);
    assign re_addr  = pend_addr[5:0];

endmodule

`default_nettype wire

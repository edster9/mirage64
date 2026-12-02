//////////////////////////////////////////////////////////////////////
// Author: Russell Merrick
//////////////////////////////////////////////////////////////////////
// This file contains the UART Transmitter.  This transmitter is able
// to transmit 8 bits of serial data, one start bit, one stop bit,
// and no parity bit.  When transmit is complete o_Tx_done will be
// driven high for one clock cycle.
//
// Set Parameter CLKS_PER_BIT as follows:
// CLKS_PER_BIT = (Frequency of i_Clock)/(Frequency of UART)
// Example: 25 MHz Clock, 115200 baud UART
// (25000000)/(115200) = 217

module UART_TX #(
    parameter integer CLKS_PER_BIT = 217
) (
    input            i_Rst_L,
    input            i_Clock,
    input            i_TX_DV,
    input      [7:0] i_TX_Byte,
    output reg       o_TX_Active,
    output reg       o_TX_Serial,
    output reg       o_TX_Done
);

  localparam integer Idle = 2'b00;
  localparam integer TxStartBit = 2'b01;
  localparam integer TxDataBits = 2'b10;
  localparam integer TxStopBit = 2'b11;

  reg [2:0] r_SM_Main;
  reg [$clog2(CLKS_PER_BIT):0] r_Clock_Count;
  reg [2:0] r_Bit_Index;
  reg [7:0] r_TX_Data;


  // Purpose: Control TX state machine
  always @(posedge i_Clock or negedge i_Rst_L) begin
    if (~i_Rst_L) begin
      r_SM_Main <= 3'b000;
    end else begin

      o_TX_Done <= 1'b0;

      case (r_SM_Main)
        Idle: begin
          o_TX_Serial   <= 1'b1;  // Drive Line High for Idle
          r_Clock_Count <= 0;
          r_Bit_Index   <= 0;

          if (i_TX_DV == 1'b1) begin
            o_TX_Active <= 1'b1;
            r_TX_Data   <= i_TX_Byte;
            r_SM_Main   <= TxStartBit;
          end else r_SM_Main <= Idle;
        end  // case: Idle


        // Send out Start Bit. Start bit = 0
        TxStartBit: begin
          o_TX_Serial <= 1'b0;

          // Wait CLKS_PER_BIT-1 clock cycles for start bit to finish
          if (r_Clock_Count < CLKS_PER_BIT - 1) begin
            r_Clock_Count <= r_Clock_Count + 1;
            r_SM_Main     <= TxStartBit;
          end else begin
            r_Clock_Count <= 0;
            r_SM_Main     <= TxDataBits;
          end
        end  // case: TxStartBit


        // Wait CLKS_PER_BIT-1 clock cycles for data bits to finish
        TxDataBits: begin
          o_TX_Serial <= r_TX_Data[r_Bit_Index];

          if (r_Clock_Count < CLKS_PER_BIT - 1) begin
            r_Clock_Count <= r_Clock_Count + 1;
            r_SM_Main     <= TxDataBits;
          end else begin
            r_Clock_Count <= 0;

            // Check if we have sent out all bits
            if (r_Bit_Index < 7) begin
              r_Bit_Index <= r_Bit_Index + 1;
              r_SM_Main   <= TxDataBits;
            end else begin
              r_Bit_Index <= 0;
              r_SM_Main   <= TxStopBit;
            end
          end
        end  // case: TxDataBits


        // Send out Stop bit.  Stop bit = 1
        TxStopBit: begin
          o_TX_Serial <= 1'b1;

          // Wait CLKS_PER_BIT-1 clock cycles for Stop bit to finish
          if (r_Clock_Count < CLKS_PER_BIT - 1) begin
            r_Clock_Count <= r_Clock_Count + 1;
            r_SM_Main     <= TxStopBit;
          end else begin
            o_TX_Done     <= 1'b1;
            r_Clock_Count <= 0;
            r_SM_Main     <= Idle;
            o_TX_Active   <= 1'b0;
          end
        end  // case: TxStopBit

        default: r_SM_Main <= Idle;

      endcase
    end  // else: !if(~i_Rst_L)
  end  // always @ (posedge i_Clock or negedge i_Rst_L)


endmodule

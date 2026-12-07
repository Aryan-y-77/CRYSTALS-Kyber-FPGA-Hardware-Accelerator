//=============================================================================
// poly_ram.v -- polynomial storage: 16 slots x 256 coefficients.
// One 24-bit word holds a coefficient pair {c[2w+1], c[2w]} (w = 0..127),
// as in Xing & Li Fig. 5. Words are split over two banks by the parity
// (XOR of all 7 bits) of w, so the two words of ANY NTT butterfly
// (w and w+len, which differ in exactly one bit) sit in different banks
// and can be read together, and written back together, every cycle.
//   bank(w)  = ^w        local address = {slot[3:0], w[6:1]}
// Each bank is a simple dual-port RAM (1 read port, 1 write port),
// read latency 1. Each bank maps to one RAMB36 (1024 x 24 used).
// Replaces Module5_RAM_Controller for the integrated core (that module's
// 1-cycle write-back pipeline cannot cover the 3..5-cycle unit latencies).
//=============================================================================
`timescale 1ns / 1ps
module poly_ram (
    input  wire        clk,
    // bank 0
    input  wire        re0, input wire [9:0] ra0, output reg [23:0] rd0,
    input  wire        we0, input wire [9:0] wa0, input wire [23:0] wd0,
    // bank 1
    input  wire        re1, input wire [9:0] ra1, output reg [23:0] rd1,
    input  wire        we1, input wire [9:0] wa1, input wire [23:0] wd1
);
    (* ram_style = "block" *) reg [23:0] bank0 [0:1023];
    (* ram_style = "block" *) reg [23:0] bank1 [0:1023];

    always @(posedge clk) begin
        if (we0) bank0[wa0] <= wd0;
        if (re0) rd0 <= bank0[ra0];
    end
    always @(posedge clk) begin
        if (we1) bank1[wa1] <= wd1;
        if (re1) rd1 <= bank1[ra1];
    end
endmodule

//=============================================================================
// basemul_unit.v -- Kyber point-wise multiply of one coefficient pair with
// optional accumulate, Karatsuba form (Xing & Li 2021, Eq. 10/11):
//   m0 = a0*b0   m1 = a1*b1   m2 = (a0+a1)*(b0+b1)   m3 = m1*zeta
//   r0 = m0 + m3 (+acc0)      r1 = m2 - m0 - m1 (+acc1)
// Fully pipelined: one pair per cycle, LATENCY = 8, uses 4 reduc.v instances
// (STAGES = 2 each, for 100 MHz timing).
// Deviation from the paper: the paper time-shares the two butterfly
// multipliers (PWM0/PWM1); this unit uses its own 4 multipliers so the
// schedule stays simple. Result is identical.
//=============================================================================
`timescale 1ns / 1ps
module basemul_unit #(
    parameter TW = 12                    // tag width carried alongside data
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          in_valid,
    input  wire [11:0]   a0, a1, b0, b1, zeta, acc0, acc1,
    input  wire          acc_en,
    input  wire [TW-1:0] tag_in,
    output reg           out_valid,
    output reg  [11:0]   r0, r1,
    output reg  [TW-1:0] tag_out
);
    localparam [11:0] Q = 12'd3329;
    function [11:0] madd(input [11:0] a, input [11:0] b);
        reg [12:0] s; begin s = a + b; madd = (s >= Q) ? (s - Q) : s[11:0]; end
    endfunction
    function [11:0] msub(input [11:0] a, input [11:0] b);
        begin msub = (a >= b) ? (a - b) : (a + Q - b); end
    endfunction

    // ---- stage P : register operands and the Karatsuba sums (timing)
    reg [11:0] a0p, a1p, b0p, b1p, sap, sbp, zp, c0p, c1p;
    reg [TW-1:0] tgp;
    reg vp;
    always @(posedge clk) begin
        a0p <= a0; a1p <= a1; b0p <= b0; b1p <= b1;
        sap <= madd(a0, a1); sbp <= madd(b0, b1);
        zp  <= zeta;
        c0p <= acc_en ? acc0 : 12'd0;
        c1p <= acc_en ? acc1 : 12'd0;
        tgp <= tag_in;
        vp  <= rst ? 1'b0 : in_valid;
    end

    // ---- stage 0 -> 1 : three products
    reg [23:0] p0, p1, p2;
    reg [11:0] z1, c01, c11;
    reg [TW-1:0] tg1;
    reg v1;
    always @(posedge clk) begin
        p0 <= a0p * b0p;
        p1 <= a1p * b1p;
        p2 <= sap * sbp;
        z1 <= zp;
        c01 <= c0p;
        c11 <= c1p;
        tg1 <= tgp;
        v1  <= rst ? 1'b0 : vp;
    end

    // ---- stage 1 -> 2 : reduce m0, m1, m2 (2 register stages)
    wire [11:0] m0, m1, m2;
    reduc #(.STAGES(2)) u_r0 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p0), .out_valid(), .res(m0), .quo(), .in_ready());
    reduc #(.STAGES(2)) u_r1 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p1), .out_valid(), .res(m1), .quo(), .in_ready());
    reduc #(.STAGES(2)) u_r2 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p2), .out_valid(), .res(m2), .quo(), .in_ready());
    reg [11:0] z1b, c01b, c11b, z2, c02, c12;
    reg [TW-1:0] tg1b, tg2;
    reg v1b, v2;
    always @(posedge clk) begin
        z1b <= z1; c01b <= c01; c11b <= c11; tg1b <= tg1;
        v1b <= rst ? 1'b0 : v1;
        z2 <= z1b; c02 <= c01b; c12 <= c11b; tg2 <= tg1b;
        v2 <= rst ? 1'b0 : v1b;
    end

    // ---- stage 2 -> 3 : m3 product, partial sums
    reg [23:0] p3;
    reg [11:0] m0_3, h1_3, c03, c13;
    reg [TW-1:0] tg3;
    reg v3;
    always @(posedge clk) begin
        p3   <= m1 * z2;
        m0_3 <= m0;
        h1_3 <= msub(m2, madd(m0, m1));
        c03 <= c02; c13 <= c12; tg3 <= tg2;
        v3 <= rst ? 1'b0 : v2;
    end

    // ---- stage 3 -> 4 : reduce m3 (2 register stages)
    wire [11:0] m3;
    reduc #(.STAGES(2)) u_r3 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p3), .out_valid(), .res(m3), .quo(), .in_ready());
    reg [11:0] m0_3b, h1_3b, c03b, c13b, m0_4, h1_4, c04, c14;
    reg [TW-1:0] tg3b, tg4;
    reg v3b, v4;
    always @(posedge clk) begin
        m0_3b <= m0_3; h1_3b <= h1_3; c03b <= c03; c13b <= c13; tg3b <= tg3;
        v3b <= rst ? 1'b0 : v3;
        m0_4 <= m0_3b; h1_4 <= h1_3b; c04 <= c03b; c14 <= c13b; tg4 <= tg3b;
        v4 <= rst ? 1'b0 : v3b;
    end

    // ---- stage 4 -> 5 : final adds + accumulate
    always @(posedge clk) begin
        r0 <= madd(madd(m0_4, m3), c04);
        r1 <= madd(h1_4, c14);
        tag_out <= tg4;
        out_valid <= rst ? 1'b0 : v4;
    end
endmodule

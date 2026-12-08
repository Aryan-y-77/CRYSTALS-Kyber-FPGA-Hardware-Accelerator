//=============================================================================
// File        : Butterfly.v
// Module      : butterfly_ntt
// Owner       : Aryan (MODULE 2) -- latency fix during integration (Step 4)
// Reference   : Xing & Li, TCHES 2021, Algorithms 2 & 3, Section 3.1
//
// WHAT CHANGED IN STEP 4 (integration)
//   * The old version assumed reduc.v was combinational. The real reduc.v
//     registers its output, so 64/67 checks failed. This version is a fixed
//     6-stage pipeline built around reduc.v (STAGES = 2), for 100 MHz:
//        stage I   : input registers (cuts the sequencer's mux path)
//        stage P   : operand prep (INTT (u-t)/2, (u+t)/2)  -> prep registers
//        stage 0   : 12x12 multiply                      -> product register
//        stage 1-2 : reduc.v, 2 internal register stages -> res
//        stage 3   : modular add / sub                   -> coeff_U / coeff_T
//     out_valid follows in_valid exactly LATENCY = 6 cycles later.
//     One new butterfly can be issued EVERY cycle (fully pipelined).
//   * No back-pressure: the integrated NTT sequencer uses a fixed schedule
//     and never stalls, so out_ready is ignored (kept for port compatibility).
//   * Only the NTT (CT) and INTT (GS) codes of Table 1 are implemented.
//     PWM0/PWM1/INTTm/COMPs/DECOMP are handled elsewhere in the integrated
//     core (rtl/basemul_unit.v and rtl/poly_io.v) and produce zero here.
//     Deviation from the paper: the paper folds PWM into the butterfly pair.
//
// Math (q = 3329):
//   NTT  (CT, DIT): U = u + w*t        T = u - w*t
//   INTT (GS, DIF): U = (u + t)/2      T = w*(u - t)/2
//   with w = -zeta for INTT, the per-stage /2 gives the 1/128 scaling over
//   7 stages (no separate x n^-1 pass, and NO extra 2^-1 in the ROM).
//   ADD / SUB passes reuse NTT mode with w = 1: U = u + t, T = u - t.
//=============================================================================
`timescale 1ns / 1ps

module butterfly_ntt (
    input  wire        clk,
    input  wire        rst,
    input  wire        in_valid,
    input  wire [11:0] coeff_u,
    input  wire [11:0] coeff_t,
    input  wire [11:0] twiddle_factor,
    input  wire [9:0]  op_sel,
    input  wire [2:0]  stage_idx,        // unused (twiddle resolved upstream)
    output reg         out_valid,
    output reg  [11:0] coeff_U,
    output reg  [11:0] coeff_T,
    input  wire        out_ready         // unused: fixed schedule, no stalls
);
    localparam [11:0] Q = 12'd3329;
    localparam [9:0] OP_NTT  = 10'b11_0000_0000;
    localparam [9:0] OP_INTT = 10'b00_0111_0000;

    function [11:0] mod_add(input [11:0] a, input [11:0] b);
        reg [12:0] s;
        begin
            s = a + b;
            mod_add = (s >= Q) ? (s - Q) : s[11:0];
        end
    endfunction

    function [11:0] mod_sub(input [11:0] a, input [11:0] b);
        begin
            mod_sub = (a >= b) ? (a - b) : (a + Q - b);
        end
    endfunction

    function [11:0] mod_half(input [11:0] a);   // a * 2^-1 mod q
        reg [12:0] t;
        begin
            t = a[0] ? ({1'b0, a} + Q) : {1'b0, a};
            mod_half = t[12:1];
        end
    endfunction

    // ---------------- stage P : operand prep (registered, keeps the
    // add/sub/halve carry chains out of the multiplier's input path)
    // ---------------- stage I : input registers
    reg  [11:0] u_i, t_i, tw_i;
    reg         ntt_i, intt_i, v_i;
    always @(posedge clk) begin
        if (rst) begin
            v_i <= 1'b0; u_i <= 12'd0; t_i <= 12'd0; tw_i <= 12'd0; ntt_i <= 1'b0; intt_i <= 1'b0;
        end else begin
            v_i <= in_valid; u_i <= coeff_u; t_i <= coeff_t; tw_i <= twiddle_factor;
            ntt_i <= (op_sel == OP_NTT); intt_i <= (op_sel == OP_INTT);
        end
    end
    wire is_ntt  = ntt_i;
    wire is_intt = intt_i;
    reg  [11:0] mul_in, a_pre, tw_p;
    reg  [1:0]  mode_p;
    reg         v_p;
    always @(posedge clk) begin
        if (rst) begin
            v_p <= 1'b0; mul_in <= 12'd0; a_pre <= 12'd0; tw_p <= 12'd0; mode_p <= 2'b00;
        end else begin
            v_p    <= v_i;
            mul_in <= is_intt ? mod_half(mod_sub(u_i, t_i)) : t_i;
            a_pre  <= is_intt ? mod_half(mod_add(u_i, t_i)) : u_i;
            tw_p   <= tw_i;
            mode_p <= {is_intt, is_ntt};
        end
    end

    // ---------------- stage 0 : multiply

    reg  [23:0] prod_s1;
    reg  [11:0] a_s1;          // NTT: u          INTT: (u+t)/2
    reg  [1:0]  mode_s1;       // {intt, ntt}
    reg         v_s1;

    always @(posedge clk) begin
        if (rst) begin
            v_s1 <= 1'b0; prod_s1 <= 24'd0; a_s1 <= 12'd0; mode_s1 <= 2'b00;
        end else begin
            v_s1    <= v_p;
            prod_s1 <= mul_in * tw_p;
            a_s1    <= a_pre;
            mode_s1 <= mode_p;
        end
    end

    // ---------------- stage 1-2 : Barrett reduction (2 register stages)
    wire [11:0] red_res, red_quo;
    wire        red_v;
    reduc #(.STAGES(2)) u_reduc (
        .clk(clk), .rst(rst), .in_valid(1'b1), .prod(prod_s1),
        .out_valid(red_v), .res(red_res), .quo(red_quo), .in_ready()
    );

    reg  [11:0] a_s1b, a_s2;
    reg  [1:0]  mode_s1b, mode_s2;
    reg         v_s1b, v_s2;
    always @(posedge clk) begin
        if (rst) begin
            v_s1b <= 1'b0; a_s1b <= 12'd0; mode_s1b <= 2'b00;
            v_s2 <= 1'b0; a_s2 <= 12'd0; mode_s2 <= 2'b00;
        end else begin
            v_s1b <= v_s1;  a_s1b <= a_s1;  mode_s1b <= mode_s1;
            v_s2  <= v_s1b; a_s2  <= a_s1b; mode_s2  <= mode_s1b;
        end
    end

    // ---------------- stage 2 : add / sub
    always @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0; coeff_U <= 12'd0; coeff_T <= 12'd0;
        end else begin
            out_valid <= v_s2;
            if (mode_s2[0]) begin                 // NTT (and ADD/SUB with w=1)
                coeff_U <= mod_add(a_s2, red_res);
                coeff_T <= mod_sub(a_s2, red_res);
            end else if (mode_s2[1]) begin        // INTT
                coeff_U <= a_s2;
                coeff_T <= red_res;
            end else begin
                coeff_U <= 12'd0;
                coeff_T <= 12'd0;
            end
        end
    end
endmodule

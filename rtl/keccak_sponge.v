//=============================================================================
// keccak_sponge.v -- generic FIPS 202 sponge, 32-bit word interface,
// one Keccak round per cycle (24 cycles per permutation, as in Xing & Li).
//   mode 0 : SHA3-256  (rate 34 words, suffix 0x06)
//   mode 1 : SHA3-512  (rate 18 words, suffix 0x06)
//   mode 2 : SHAKE256  (rate 34 words, suffix 0x1F)
//   mode 3 : SHAKE128  (rate 42 words, suffix 0x1F)
// Absorb: words little-endian; on the last word in_nbytes (1..4) says how
// many bytes are valid (upper bytes must be zero). Padding is automatic.
// Squeeze: out_valid/out_ready stream, runs until 'stop'.
//=============================================================================
`timescale 1ns / 1ps
module keccak_sponge (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,          // clears state, latches mode
    input  wire [1:0]  mode,
    input  wire        stop,           // end squeezing -> idle
    input  wire        in_valid,
    output wire        in_ready,
    input  wire [31:0] in_data,
    input  wire        in_last,
    input  wire [2:0]  in_nbytes,
    output wire        out_valid,
    input  wire        out_ready,
    output wire [31:0] out_data,
    output wire        idle
);
    localparam [2:0] S_IDLE = 3'd0, S_ABS = 3'd1, S_SUF = 3'd2, S_PAD = 3'd3,
                     S_PERM = 3'd4, S_SQZ = 3'd5;
    reg  [2:0]    st, ret;
    reg  [1599:0] A;
    reg  [4:0]    rnd;
    reg  [5:0]    wptr;
    reg  [1:0]    md;
    reg  [2:0]    last_nb;            // bytes valid in the last absorbed word

    wire [5:0] RATE = (md == 2'd1) ? 6'd18 : (md == 2'd3) ? 6'd42 : 6'd34;
    wire [7:0] SUF  = md[1] ? 8'h1F : 8'h06;

    wire [1599:0] A_next;
    keccak_round u_round (.s_in(A), .rnd(rnd), .s_out(A_next));

    wire [31:0] cur_word = A[wptr*32 +: 32];
    assign in_ready  = (st == S_ABS) && (wptr != RATE);
    assign out_valid = (st == S_SQZ) && (wptr != RATE);
    assign out_data  = cur_word;
    assign idle      = (st == S_IDLE);

    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; ret <= S_IDLE; A <= 1600'd0; rnd <= 5'd0; wptr <= 6'd0;
            md <= 2'd0; last_nb <= 3'd0;
        end else if (start) begin
            st <= S_ABS; A <= 1600'd0; wptr <= 6'd0; md <= mode; rnd <= 5'd0;
        end else if (stop) begin
            st <= S_IDLE;
        end else begin
            case (st)
            S_ABS: begin
                if (wptr == RATE) begin
                    st <= S_PERM; ret <= S_ABS; rnd <= 5'd0;
                end else if (in_valid) begin
                    if (in_last && in_nbytes != 3'd4)          // suffix fits in this word
                        A[wptr*32 +: 32] <= cur_word ^ in_data ^ ({24'd0, SUF} << (8 * in_nbytes));
                    else
                        A[wptr*32 +: 32] <= cur_word ^ in_data;
                    wptr <= wptr + 6'd1;
                    if (in_last) begin
                        last_nb <= in_nbytes;
                        st <= (in_nbytes == 3'd4) ? S_SUF : S_PAD;
                    end
                end
            end
            S_SUF: begin                                        // suffix starts a new word
                if (wptr == RATE) begin
                    st <= S_PERM; ret <= S_SUF; rnd <= 5'd0;
                end else begin
                    A[wptr*32 +: 32] <= cur_word ^ {24'd0, SUF};
                    st <= S_PAD;
                end
            end
            S_PAD: begin                                        // 0x80 in last byte of the block
                A[(RATE - 6'd1)*32 + 31] <= ~A[(RATE - 6'd1)*32 + 31];
                st <= S_PERM; ret <= S_SQZ; rnd <= 5'd0;
            end
            S_PERM: begin
                A <= A_next;
                if (rnd == 5'd23) begin
                    st <= ret; wptr <= 6'd0;
                end else rnd <= rnd + 5'd1;
            end
            S_SQZ: begin
                if (wptr == RATE) begin
                    st <= S_PERM; ret <= S_SQZ; rnd <= 5'd0;
                end else if (out_ready) begin
                    wptr <= wptr + 6'd1;
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

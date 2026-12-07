//=============================================================================
// keccak_round.v -- one Keccak-f[1600] round (theta, rho, pi, chi, iota),
// purely combinational. Round logic taken from keccak_sampler.v (Vedh,
// Module 3), rewritten on a flat 1600-bit vector.
// Reason: the original always @* block reads ARRAYS (A[], C[], B[]); Icarus
// re-evaluates it on array writes but Vivado xsim did not (119 errors in
// xsim). Here every signal is a plain vector, so both simulators agree.
// Lane (x,y) = s[64*(5*y+x) +: 64], FIPS 202 bit order.
//=============================================================================
`timescale 1ns / 1ps
module keccak_round (
    input  wire [1599:0] s_in,
    input  wire [4:0]    rnd,
    output wire [1599:0] s_out
);
    function [63:0] rc(input [4:0] i);
        case (i)
          5'd0 :rc=64'h0000000000000001; 5'd1 :rc=64'h0000000000008082;
          5'd2 :rc=64'h800000000000808A; 5'd3 :rc=64'h8000000080008000;
          5'd4 :rc=64'h000000000000808B; 5'd5 :rc=64'h0000000080000001;
          5'd6 :rc=64'h8000000080008081; 5'd7 :rc=64'h8000000000008009;
          5'd8 :rc=64'h000000000000008A; 5'd9 :rc=64'h0000000000000088;
          5'd10:rc=64'h0000000080008009; 5'd11:rc=64'h000000008000000A;
          5'd12:rc=64'h000000008000808B; 5'd13:rc=64'h800000000000008B;
          5'd14:rc=64'h8000000000008089; 5'd15:rc=64'h8000000000008003;
          5'd16:rc=64'h8000000000008002; 5'd17:rc=64'h8000000000000080;
          5'd18:rc=64'h000000000000800A; 5'd19:rc=64'h800000008000000A;
          5'd20:rc=64'h8000000080008081; 5'd21:rc=64'h8000000000008080;
          5'd22:rc=64'h0000000080000001; default:rc=64'h8000000080008008;
        endcase
    endfunction

    // rho offsets indexed by 5*y+x
    function integer rho(input integer idx);
        case (idx)
          0:rho=0;   1:rho=1;   2:rho=62;  3:rho=28;  4:rho=27;
          5:rho=36;  6:rho=44;  7:rho=6;   8:rho=55;  9:rho=20;
         10:rho=3;  11:rho=10; 12:rho=43; 13:rho=25; 14:rho=39;
         15:rho=41; 16:rho=45; 17:rho=15; 18:rho=21; 19:rho=8;
         20:rho=18; 21:rho=2;  22:rho=61; 23:rho=56; default:rho=14;
        endcase
    endfunction

    // Single combinational block on flat vectors (no arrays are read, so it
    // simulates identically in Icarus and xsim, and fast).
    reg [319:0]  C, D;
    reg [1599:0] th, bb, ch;
    reg [63:0]   t;
    integer x, y, r;
    always @(*) begin
        for (x = 0; x < 5; x = x + 1)
            C[64*x +: 64] = s_in[64*x +: 64] ^ s_in[64*(x+5) +: 64] ^ s_in[64*(x+10) +: 64]
                          ^ s_in[64*(x+15) +: 64] ^ s_in[64*(x+20) +: 64];
        for (x = 0; x < 5; x = x + 1) begin
            t = C[64*((x+1)%5) +: 64];
            D[64*x +: 64] = C[64*((x+4)%5) +: 64] ^ {t[62:0], t[63]};
        end
        for (y = 0; y < 5; y = y + 1)
            for (x = 0; x < 5; x = x + 1)
                th[64*(5*y+x) +: 64] = s_in[64*(5*y+x) +: 64] ^ D[64*x +: 64];
        // rho + pi : B[y][(2x+3y)%5] = rot(A[x][y], r[x][y])
        for (y = 0; y < 5; y = y + 1)
            for (x = 0; x < 5; x = x + 1) begin
                t = th[64*(5*y+x) +: 64];
                r = rho(5*y+x);
                bb[64*(5*((2*x+3*y)%5)+y) +: 64] = (r == 0) ? t : ((t << r) | (t >> (64 - r)));
            end
        // chi
        for (y = 0; y < 5; y = y + 1)
            for (x = 0; x < 5; x = x + 1)
                ch[64*(5*y+x) +: 64] = bb[64*(5*y+x) +: 64]
                    ^ (~bb[64*(5*y+(x+1)%5) +: 64] & bb[64*(5*y+(x+2)%5) +: 64]);
        // iota
        ch[63:0] = ch[63:0] ^ rc(rnd);
    end
    assign s_out = ch;
endmodule

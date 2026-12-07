//=============================================================================
// hash_unit.v -- runs one hash-type macro-instruction on keccak_sponge.
//   K_H256  : rf[rd]          = SHA3-256(src)
//   K_H512  : rf[rd], rf[rd+1]= SHA3-512(src)
//   K_KDF   : rf[rd]          = SHAKE256(src, 32)
//   K_SAMPA : slot[sd] = Parse(SHAKE128(rf[ra] || x || y))   uniform sampler
//   K_SAMPC : slot[sd] = CBD_2(SHAKE256(rf[ra] || nonce))    eta = 2 (K=3)
// src: 0 = iobuf[addr .. addr+n-1], 1 = rf[ra], 2 = rf[ra] || rf[rb]
// Sampling logic (rejection sampling on 12-bit fields, CBD with 4 bits per
// coefficient) follows keccak_sampler.v (Vedh); the sampler now writes
// straight into poly_ram with back-pressure on the sponge, fixing the
// "free-running, no consumer" problem of the original module.
//=============================================================================
`timescale 1ns / 1ps
module hash_unit (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [2:0]  kind,
    input  wire [1:0]  src,
    input  wire [10:0] addr,
    input  wire [9:0]  n,
    input  wire [2:0]  ra, rb, rd,
    input  wire [7:0]  imm,
    input  wire [3:0]  sd,
    output reg         done,
    // iobuf read port (1-cycle latency)
    output reg         iob_re,
    output reg  [10:0] iob_ra,
    input  wire [31:0] iob_rd,
    // register file: one read port (combinational), one write port
    output reg  [5:0]  rf_ra,
    input  wire [31:0] rf_rd,
    output reg         rf_we,
    output reg  [5:0]  rf_wa,
    output reg  [31:0] rf_wd,
    // poly_ram write (one word per cycle)
    output reg         pw_en,
    output reg         pw_bank,
    output reg  [9:0]  pw_addr,
    output reg  [23:0] pw_data
);
    localparam [2:0] K_H256 = 3'd0, K_H512 = 3'd1, K_KDF = 3'd2, K_SAMPA = 3'd3, K_SAMPC = 3'd4;
    localparam [11:0] Q = 12'd3329;

    reg  [2:0]  kd;
    reg  [1:0]  sr;
    reg  [10:0] a0;
    reg  [9:0]  nw;            // words to absorb (incl. tail word)
    reg  [2:0]  ra_r, rb_r, rd_r;
    reg  [7:0]  im;
    reg  [3:0]  sd_r;
    reg         busy;

    // ---------------- sponge
    reg         sp_start, sp_stop;
    reg  [1:0]  sp_mode;
    wire        sp_in_ready, sp_out_valid, sp_idle;
    wire [31:0] sp_out;
    reg         sp_out_ready;
    // feeder fifo (depth 4)
    reg  [31:0] ff_d [0:3];
    reg  [2:0]  ff_l [0:3];    // {last, nbytes-1}
    reg  [1:0]  ff_wp, ff_rp;
    reg  [2:0]  ff_cnt;
    wire        ff_pop = (ff_cnt != 3'd0) && sp_in_ready;
    wire [31:0] head_d = ff_d[ff_rp];
    wire [2:0]  head_l = ff_l[ff_rp];

    keccak_sponge u_sp (.clk(clk), .rst(rst), .start(sp_start), .mode(sp_mode), .stop(sp_stop),
        .in_valid(ff_cnt != 3'd0), .in_ready(sp_in_ready), .in_data(head_d),
        .in_last(head_l[2]), .in_nbytes({1'b0, head_l[1:0]} + 3'd1),
        .out_valid(sp_out_valid), .out_ready(sp_out_ready), .out_data(sp_out), .idle(sp_idle));

    // ---------------- feeder: issue word reads, data lands in fifo next cycle
    reg  [9:0]  fidx;          // next word index to issue
    reg         f_v;           // a read was issued last cycle
    reg  [9:0]  f_idx_d;
    reg         f_reg_d;       // last issue came from rf (else iobuf)
    reg  [31:0] f_rf_data;     // rf data captured at issue time
    wire        tail_word = (kd == K_SAMPA || kd == K_SAMPC) && (fidx == 10'd8);
    wire        can_issue = busy && (fidx < nw) && ((ff_cnt + {2'd0, f_v}) < 3'd4);

    always @(*) begin
        iob_re = 1'b0; iob_ra = a0 + fidx;
        rf_ra  = (fidx < 10'd8) ? {ra_r, fidx[2:0]} : {rb_r, fidx[2:0]};
        if (can_issue && sr == 2'd0) iob_re = 1'b1;
    end

    // ---------------- squeeze side
    reg  [5:0]  ocnt;          // digest words captured
    reg  [63:0] ub;            // uniform bit buffer
    reg  [6:0]  uc;            // bits in ub
    reg  [8:0]  ncoef;         // coefficients produced
    reg  [11:0] c_even;
    reg  [31:0] cw;            // CBD word being expanded
    reg  [2:0]  cq;            // CBD quarters left (0 = need word)
    reg         sq_done;

    function [11:0] cbd2(input [3:0] b);
        reg [1:0] x, y;
        begin
            x = b[0] + b[1]; y = b[2] + b[3];
            cbd2 = (x >= y) ? (x - y) : (Q - (y - x));
        end
    endfunction

    wire is_dig = (kd == K_H256) || (kd == K_H512) || (kd == K_KDF);
    wire [5:0] dig_words = (kd == K_H512) ? 6'd16 : 6'd8;
    // uniform: can take a word if buffer has room after this cycle's 12-bit consume
    wire u_take12 = (uc >= 7'd12);
    wire [6:0] uc_after = u_take12 ? (uc - 7'd12) : uc;
    wire u_room = (uc_after <= 7'd32);

    always @(*) begin
        sp_out_ready = 1'b0;
        if (busy && !sq_done) begin
            if (is_dig) sp_out_ready = 1'b1;
            else if (kd == K_SAMPA) sp_out_ready = u_room && (ncoef != 9'd256);
            else sp_out_ready = (cq == 3'd0) && (ncoef != 9'd256);
        end
    end

    wire [6:0] wid = ncoef[7:1];   // poly word index for the pair just completed

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; done <= 1'b0; sp_start <= 1'b0; sp_stop <= 1'b0;
            ff_wp <= 2'd0; ff_rp <= 2'd0; ff_cnt <= 3'd0; f_v <= 1'b0;
            rf_we <= 1'b0; pw_en <= 1'b0; sq_done <= 1'b0;
        end else begin
            done <= 1'b0; sp_start <= 1'b0; sp_stop <= 1'b0; rf_we <= 1'b0; pw_en <= 1'b0;
            if (start && !busy) begin
                busy <= 1'b1; kd <= kind; a0 <= addr;
                sr <= (kind == K_SAMPA || kind == K_SAMPC) ? 2'd1 : src;   // samplers: seed in rf[ra]
                ra_r <= ra; rb_r <= rb;
                rd_r <= rd; im <= imm; sd_r <= sd;
                nw <= (kind == K_SAMPA || kind == K_SAMPC) ? 10'd9 :
                      (src == 2'd0) ? n : (src == 2'd1) ? 10'd8 : 10'd16;
                sp_mode <= (kind == K_H256) ? 2'd0 : (kind == K_H512) ? 2'd1 :
                           (kind == K_SAMPA) ? 2'd3 : 2'd2;
                sp_start <= 1'b1;
                fidx <= 10'd0; ocnt <= 6'd0; ub <= 64'd0; uc <= 7'd0; ncoef <= 9'd0;
                cq <= 3'd0; sq_done <= 1'b0; f_v <= 1'b0;
                ff_wp <= 2'd0; ff_rp <= 2'd0; ff_cnt <= 3'd0;
            end else if (busy) begin
                // ---- feeder issue
                f_v <= 1'b0;
                if (can_issue && !sp_start) begin
                    f_v <= 1'b1; f_idx_d <= fidx; f_reg_d <= (sr != 2'd0) || tail_word;
                    f_rf_data <= tail_word ? ((kd == K_SAMPA) ? {16'd0, 4'd0, im[7:4], 4'd0, im[3:0]}
                                                              : {24'd0, im})
                                           : rf_rd;
                    fidx <= fidx + 10'd1;
                end
                // ---- fifo push (data from last cycle's issue) / pop
                if (f_v) begin
                    ff_d[ff_wp] <= f_reg_d ? f_rf_data : iob_rd;
                    ff_l[ff_wp] <= (f_idx_d == nw - 10'd1)
                                   ? {1'b1, (kd == K_SAMPA) ? 2'd1 : (kd == K_SAMPC) ? 2'd0 : 2'd3}
                                   : 3'b011;
                    ff_wp <= ff_wp + 2'd1;
                end
                if (ff_pop) ff_rp <= ff_rp + 2'd1;
                ff_cnt <= ff_cnt + (f_v ? 3'd1 : 3'd0) - (ff_pop ? 3'd1 : 3'd0);

                // ---- squeeze consumers
                if (is_dig) begin
                    if (sp_out_valid && sp_out_ready) begin
                        rf_we <= 1'b1;
                        rf_wa <= (ocnt < 6'd8) ? {rd_r, ocnt[2:0]} : {rd_r + 3'd1, ocnt[2:0]};
                        rf_wd <= sp_out;
                        ocnt  <= ocnt + 6'd1;
                        if (ocnt == dig_words - 6'd1) sq_done <= 1'b1;
                    end
                end else if (kd == K_SAMPA) begin
                    // consume one 12-bit candidate per cycle, refill 32 bits when room
                    begin : uni
                        reg [63:0] nb_; reg [6:0] nc_;
                        nb_ = u_take12 ? (ub >> 12) : ub;
                        nc_ = uc_after;
                        if (sp_out_valid && sp_out_ready) begin
                            nb_ = nb_ | ({32'd0, sp_out} << nc_);
                            nc_ = nc_ + 7'd32;
                        end
                        ub <= nb_; uc <= nc_;
                    end
                    if (u_take12 && ncoef != 9'd256 && ub[11:0] < Q) begin
                        ncoef <= ncoef + 9'd1;
                        if (!ncoef[0]) c_even <= ub[11:0];
                        else begin
                            pw_en <= 1'b1; pw_bank <= ^wid; pw_addr <= {sd_r, wid[6:1]};
                            pw_data <= {ub[11:0], c_even};
                        end
                    end
                end else begin                              // CBD eta = 2
                    if (sp_out_valid && sp_out_ready) begin
                        cw <= sp_out; cq <= 3'd4;
                    end else if (cq != 3'd0) begin
                        pw_en <= 1'b1; pw_bank <= ^ncoef[7:1];
                        pw_addr <= {sd_r, ncoef[7:2]};
                        pw_data <= {cbd2(cw[7:4]), cbd2(cw[3:0])};
                        cw <= cw >> 8; cq <= cq - 3'd1; ncoef <= ncoef + 9'd2;
                    end
                end
                if (!is_dig && ncoef == 9'd256) sq_done <= 1'b1;

                // ---- finish: stop sponge once output is complete
                if (sq_done) begin
                    sp_stop <= 1'b1; busy <= 1'b0; done <= 1'b1;
                end
            end
        end
    end
endmodule

//=============================================================================
// poly_engine.v -- NTT / INTT / point-wise multiply-accumulate / add / sub
// over polynomial slots in poly_ram.  One operation per start pulse.
//
//   OP_NTT  : slot[sa] = NTT(slot[sa])                  (in place, 7 layers)
//   OP_INTT : slot[sa] = INTT(slot[sa])                 (in place, incl. 1/128)
//   OP_BMAC : slot[sd] = (acc ? slot[sd] : 0) + slot[sa] o slot[sb]
//   OP_ADD  : slot[sd] = slot[sa] + slot[sb]
//   OP_SUB  : slot[sd] = slot[sa] - slot[sb]
//
// NTT/INTT: two butterfly_ntt units (even / odd lane of the coefficient pair,
// sharing one twiddle, Xing & Li Sec. 3.1-3.2), one butterfly pair issued per
// cycle, 64 per layer, then a short drain so the next layer never reads a
// word that is still in the pipeline. NTT uses zeta[k], INTT uses q-zeta[k].
// Group ops: word-pair group g holds words 2g and 2g+1, one in each bank at
// local address g, so one read per bank per cycle fetches both words.
//=============================================================================
`timescale 1ns / 1ps
module poly_engine (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [2:0]  op,
    input  wire [3:0]  sa, sb, sd,
    input  wire        acc_en,
    output reg         busy,
    output reg         done,
    // poly_ram ports
    output reg         re0, output reg [9:0] ra0, input wire [23:0] rd0,
    output reg         re1, output reg [9:0] ra1, input wire [23:0] rd1,
    output reg         we0, output reg [9:0] wa0, output reg [23:0] wd0,
    output reg         we1, output reg [9:0] wa1, output reg [23:0] wd1
);
    `include "kyber_zetas.vh"
    localparam [2:0] OP_NTT = 3'd0, OP_INTT = 3'd1, OP_BMAC = 3'd2,
                     OP_ADD = 3'd3, OP_SUB = 3'd4;
    localparam [11:0] Q = 12'd3329;
    localparam [9:0] BF_NTT  = 10'b11_0000_0000;
    localparam [9:0] BF_INTT = 10'b00_0111_0000;
    localparam integer BF_LAT = 6, BM_LAT = 8;   // incl. input-prep stage + reduc STAGES = 2
    localparam integer LAYER_CYC = 64 + 2 + BF_LAT + 1;   // issue + rd + opreg + bf + 1

    // ------------------------------------------------------------ control regs
    reg [2:0]  op_r;
    reg [3:0]  sa_r, sb_r, sd_r;
    reg        acc_r;
    reg [2:0]  layer;
    reg [9:0]  cyc;          // cycle counter inside a layer / group pass
    wire       is_tf   = (op_r == OP_NTT) || (op_r == OP_INTT);
    wire       is_bmac = (op_r == OP_BMAC);
    wire [1:0] P       = is_bmac ? 2'd3 : 2'd2;           // reads per group
    wire [9:0] grp_end = is_bmac ? (10'd192 + 10'd4 + BM_LAT) : (10'd128 + 10'd4 + BF_LAT);

    // ------------------------------------------------------------ transform addressing
    wire [5:0] b_idx = cyc[5:0];
    wire       tf_issue = busy && is_tf && (cyc < 10'd64);
    reg  [2:0] lg;                 // log2(len) in words
    reg  [6:0] j, jp, kk;
    reg  [6:0] blk, off;
    always @(*) begin
        lg  = (op_r == OP_NTT) ? (3'd6 - layer) : layer;
        blk = {1'b0, b_idx} >> lg;
        off = {1'b0, b_idx} & ((7'd1 << lg) - 7'd1);
        j   = (blk << (lg + 3'd1)) | off;
        jp  = j | (7'd1 << lg);
        kk  = (op_r == OP_NTT) ? ((7'd1 << layer) + blk) : ((7'd127 >> layer) - blk);
    end
    wire [11:0] zeta_k = zeta_rom(kk);
    wire [11:0] tw_k   = (op_r == OP_NTT) ? zeta_k : (Q - zeta_k);
    wire        xbank  = ^j;

    // ------------------------------------------------------------ group addressing
    reg  [6:0]  gi;            // group index 0..63 (64 = all reads issued)
    reg  [1:0]  ph;            // read phase inside the group
    wire        grp_issue = busy && !is_tf && !gi[6];
    wire [5:0]  g_idx = gi[5:0];
    wire [3:0] rd_slot = (ph == 2'd0) ? sa_r : (ph == 2'd1) ? sb_r : sd_r;

    // ------------------------------------------------------------ read ports
    always @(*) begin
        re0 = 1'b0; re1 = 1'b0; ra0 = 10'd0; ra1 = 10'd0;
        if (tf_issue) begin
            re0 = 1'b1; re1 = 1'b1;
            ra0 = xbank ? {sa_r, jp[6:1]} : {sa_r, j[6:1]};
            ra1 = xbank ? {sa_r, j[6:1]}  : {sa_r, jp[6:1]};
        end else if (grp_issue) begin
            re0 = 1'b1; re1 = 1'b1;
            ra0 = {rd_slot, g_idx};
            ra1 = {rd_slot, g_idx};
        end
    end

    // ------------------------------------------------------------ transform pipeline
    reg        t1_v, t1_xb;  reg [9:0] t1_ax, t1_ay;  reg [11:0] t1_tw;
    reg        t2_v, t2_xb;  reg [9:0] t2_ax, t2_ay;  reg [11:0] t2_tw;
    reg [23:0] t2_x, t2_y;
    reg        t3_v, t4_v, t5_v, t6_v, t7_v, t8_v;
    reg        t3_xb, t4_xb, t5_xb, t6_xb, t7_xb, t8_xb;
    reg [9:0]  t3_ax, t4_ax, t5_ax, t6_ax, t7_ax, t8_ax, t3_ay, t4_ay, t5_ay, t6_ay, t7_ay, t8_ay;

    // group pipeline
    reg        c1_v;  reg [1:0] c1_ph;  reg [5:0] c1_g;      // read issued last cycle
    reg [23:0] opa0, opa1, opb0, opb1;
    reg        lb_v;  reg [5:0] lb_g;
    reg [23:0] lb_a0, lb_a1, lb_b0, lb_b1, lb_c0, lb_c1;
    reg        lb_vd;           // lb_v delayed: launch the bank1 word
    wire [1:0] launch = lb_v ? 2'd1 : (lb_vd ? 2'd2 : 2'd0);

    // butterfly lane inputs (shared by transform and add/sub)
    reg         bf_v;
    reg  [11:0] bf_u0, bf_t0, bf_u1, bf_t1, bf_w;
    reg  [9:0]  bf_op;
    wire        bfo_v0, bfo_v1;
    wire [11:0] U0, T0, U1, T1;

    butterfly_ntt u_bf0 (.clk(clk), .rst(rst), .in_valid(bf_v), .coeff_u(bf_u0),
        .coeff_t(bf_t0), .twiddle_factor(bf_w), .op_sel(bf_op), .stage_idx(3'd0),
        .out_valid(bfo_v0), .coeff_U(U0), .coeff_T(T0), .out_ready(1'b1));
    butterfly_ntt u_bf1 (.clk(clk), .rst(rst), .in_valid(bf_v), .coeff_u(bf_u1),
        .coeff_t(bf_t1), .twiddle_factor(bf_w), .op_sel(bf_op), .stage_idx(3'd0),
        .out_valid(bfo_v1), .coeff_U(U1), .coeff_T(T1), .out_ready(1'b1));

    // basemul
    reg         bm_v;
    reg  [11:0] bm_a0, bm_a1, bm_b0, bm_b1, bm_z, bm_c0, bm_c1;
    reg  [10:0] bm_tag;          // {bank, addr}
    wire        bmo_v;
    wire [11:0] bmo_r0, bmo_r1;
    wire [10:0] bmo_tag;
    basemul_unit #(.TW(11)) u_bm (.clk(clk), .rst(rst), .in_valid(bm_v),
        .a0(bm_a0), .a1(bm_a1), .b0(bm_b0), .b1(bm_b1), .zeta(bm_z),
        .acc0(bm_c0), .acc1(bm_c1), .acc_en(acc_r), .tag_in(bm_tag),
        .out_valid(bmo_v), .r0(bmo_r0), .r1(bmo_r1), .tag_out(bmo_tag));

    // add/sub tag delay line (matches butterfly latency)
    reg [10:0] as_tag1, as_tag2, as_tag3, as_tag4, as_tag5, as_tag6;
    reg        as_v1, as_v2, as_v3, as_v4, as_v5, as_v6;

    // launch-word selection (combinational)
    reg         lw_bank;
    reg  [23:0] lw_a, lw_b, lw_c;
    reg  [6:0]  lw_w;
    always @(*) begin
        lw_bank = (launch == 2'd2);
        lw_a = lw_bank ? lb_a1 : lb_a0;
        lw_b = lw_bank ? lb_b1 : lb_b0;
        lw_c = lw_bank ? lb_c1 : lb_c0;
        lw_w = {lb_g, lw_bank ^ (^lb_g)};          // word id held by this bank
    end
    wire [11:0] gz = zeta_rom({1'b1, lb_g});      // zeta[64 + g]

    // ------------------------------------------------------------ sequencing
    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; done <= 1'b0; cyc <= 10'd0; layer <= 3'd0;
            t1_v <= 1'b0; t2_v <= 1'b0; t3_v <= 1'b0; t4_v <= 1'b0; t5_v <= 1'b0; t6_v <= 1'b0; t7_v <= 1'b0; t8_v <= 1'b0;
            c1_v <= 1'b0; lb_v <= 1'b0; lb_vd <= 1'b0; gi <= 7'd0; ph <= 2'd0;
            as_v1 <= 1'b0; as_v2 <= 1'b0; as_v3 <= 1'b0; as_v4 <= 1'b0; as_v5 <= 1'b0; as_v6 <= 1'b0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                busy <= 1'b1; op_r <= op; sa_r <= sa; sb_r <= sb; sd_r <= sd;
                acc_r <= acc_en; cyc <= 10'd0; layer <= 3'd0; gi <= 7'd0; ph <= 2'd0;
            end else if (busy) begin
                if (is_tf) begin
                    if (cyc == LAYER_CYC - 1) begin
                        cyc <= 10'd0;
                        if (layer == 3'd6) begin busy <= 1'b0; done <= 1'b1; end
                        else layer <= layer + 3'd1;
                    end else cyc <= cyc + 10'd1;
                end else begin
                    if (cyc == grp_end) begin busy <= 1'b0; done <= 1'b1; end
                    else cyc <= cyc + 10'd1;
                end
            end

            // ---- transform: issue -> t1 (meta) -> t2 (operands) -> bf -> t5 (write)
            t1_v  <= tf_issue;
            t1_xb <= xbank;
            t1_ax <= {sa_r, j[6:1]};
            t1_ay <= {sa_r, jp[6:1]};
            t1_tw <= tw_k;
            t2_v  <= t1_v; t2_xb <= t1_xb; t2_ax <= t1_ax; t2_ay <= t1_ay; t2_tw <= t1_tw;
            t2_x  <= t1_xb ? rd1 : rd0;
            t2_y  <= t1_xb ? rd0 : rd1;
            t3_v <= t2_v; t3_xb <= t2_xb; t3_ax <= t2_ax; t3_ay <= t2_ay;
            t4_v <= t3_v; t4_xb <= t3_xb; t4_ax <= t3_ax; t4_ay <= t3_ay;
            t5_v <= t4_v; t5_xb <= t4_xb; t5_ax <= t4_ax; t5_ay <= t4_ay;
            t6_v <= t5_v; t6_xb <= t5_xb; t6_ax <= t5_ax; t6_ay <= t5_ay;
            t7_v <= t6_v; t7_xb <= t6_xb; t7_ax <= t6_ax; t7_ay <= t6_ay;
            t8_v <= t7_v; t8_xb <= t7_xb; t8_ax <= t7_ax; t8_ay <= t7_ay;

            // ---- group: read-phase counters
            if (grp_issue) begin
                if (ph == P - 2'd1) begin ph <= 2'd0; gi <= gi + 7'd1; end
                else ph <= ph + 2'd1;
            end
            // ---- group: capture operands, then launch two words
            c1_v <= grp_issue; c1_ph <= ph; c1_g <= g_idx;
            lb_v <= 1'b0;
            if (c1_v) begin
                if (c1_ph == 2'd0) begin opa0 <= rd0; opa1 <= rd1; end
                if (c1_ph == 2'd1 && is_bmac) begin opb0 <= rd0; opb1 <= rd1; end
                if (c1_ph == P - 2'd1) begin
                    lb_v <= 1'b1; lb_g <= c1_g;
                    if (is_bmac) begin
                        lb_a0 <= opa0; lb_a1 <= opa1; lb_b0 <= opb0; lb_b1 <= opb1;
                        lb_c0 <= rd0;  lb_c1 <= rd1;
                    end else begin
                        lb_a0 <= opa0; lb_a1 <= opa1; lb_b0 <= rd0; lb_b1 <= rd1;
                    end
                end
            end
            lb_vd <= lb_v;

            as_v1 <= (launch != 2'd0) && !is_bmac;
            as_tag1 <= {lw_bank, sd_r, lb_g};
            as_v2 <= as_v1; as_tag2 <= as_tag1;
            as_v3 <= as_v2; as_tag3 <= as_tag2;
            as_v4 <= as_v3; as_tag4 <= as_tag3;
            as_v5 <= as_v4; as_tag5 <= as_tag4;
            as_v6 <= as_v5; as_tag6 <= as_tag5;
        end
    end

    // ------------------------------------------------------------ unit inputs
    always @(*) begin
        // butterflies
        bf_v = 1'b0; bf_u0 = 12'd0; bf_t0 = 12'd0; bf_u1 = 12'd0; bf_t1 = 12'd0;
        bf_w = 12'd1; bf_op = BF_NTT;
        if (is_tf) begin
            bf_v  = t2_v;
            bf_u0 = t2_x[11:0];  bf_t0 = t2_y[11:0];
            bf_u1 = t2_x[23:12]; bf_t1 = t2_y[23:12];
            bf_w  = t2_tw;
            bf_op = (op_r == OP_NTT) ? BF_NTT : BF_INTT;
        end else if (!is_bmac) begin                     // ADD / SUB, w = 1
            bf_v  = (launch != 2'd0);
            bf_u0 = lw_a[11:0];  bf_t0 = lw_b[11:0];
            bf_u1 = lw_a[23:12]; bf_t1 = lw_b[23:12];
        end
        // basemul
        bm_v  = is_bmac && (launch != 2'd0);
        bm_a0 = lw_a[11:0]; bm_a1 = lw_a[23:12];
        bm_b0 = lw_b[11:0]; bm_b1 = lw_b[23:12];
        bm_c0 = lw_c[11:0]; bm_c1 = lw_c[23:12];
        bm_z  = lw_w[0] ? (Q - gz) : gz;
        bm_tag = {lw_bank, sd_r, lb_g};
    end

    // ------------------------------------------------------------ write ports
    always @(*) begin
        we0 = 1'b0; we1 = 1'b0; wa0 = 10'd0; wa1 = 10'd0; wd0 = 24'd0; wd1 = 24'd0;
        if (is_tf) begin
            if (t8_v) begin
                we0 = 1'b1; we1 = 1'b1;
                wa0 = t8_xb ? t8_ay : t8_ax;
                wa1 = t8_xb ? t8_ax : t8_ay;
                wd0 = t8_xb ? {T1, T0} : {U1, U0};
                wd1 = t8_xb ? {U1, U0} : {T1, T0};
            end
        end else if (is_bmac) begin
            if (bmo_v) begin
                if (bmo_tag[10]) begin we1 = 1'b1; wa1 = bmo_tag[9:0]; wd1 = {bmo_r1, bmo_r0}; end
                else             begin we0 = 1'b1; wa0 = bmo_tag[9:0]; wd0 = {bmo_r1, bmo_r0}; end
            end
        end else begin
            if (as_v6) begin
                if (as_tag6[10]) begin we1 = 1'b1; wa1 = as_tag6[9:0];
                    wd1 = (op_r == OP_ADD) ? {U1, U0} : {T1, T0}; end
                else begin we0 = 1'b1; wa0 = as_tag6[9:0];
                    wd0 = (op_r == OP_ADD) ? {U1, U0} : {T1, T0}; end
            end
        end
    end
endmodule

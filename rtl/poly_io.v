//=============================================================================
// poly_io.v -- move polynomials between poly_ram and byte strings.
//   K_UNPACK : slot = Decompress_d(Decode_d(iobuf[addr..]))   d = 12/10/4
//   K_PACK   : iobuf[addr..] = Encode_d(Compress_d(slot))      (or COMPARE)
//   K_M2P    : slot = Decompress_1(Decode_1(rf[reg]))          message -> poly
//   K_P2M    : rf[reg] = Encode_1(Compress_1(slot))            poly -> message
// Bit packing is little-endian with a shift register, the same scheme as
// client_io_packer.v (Bhoomi) and Xing & Li Sec. 3.5. Changes vs. that module:
//   * adds the 1-bit message mode and the FO compare mode (no Encode needed:
//     the packed words are compared against the stored ciphertext directly)
//   * Compress uses reduc.v's exact quotient: floor((x*2^d + q/2) / q)
//     instead of '/' and '%' (which would synthesise a divider).
//   * Decompress_d(y) = (y*q + 2^(d-1)) >> d  (constant multiply + shift)
//=============================================================================
`timescale 1ns / 1ps
module poly_io (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [1:0]  kind,
    input  wire [3:0]  slot,
    input  wire [10:0] addr,
    input  wire [1:0]  dsel,          // 0:12 1:10 2:4  (M2P/P2M force 1)
    input  wire        cmp,
    input  wire [2:0]  rsel,          // register for M2P / P2M
    output reg         done,
    output reg         mismatch,      // pulse: compare found a difference
    // iobuf
    output reg         iob_re, output reg [10:0] iob_ra, input wire [31:0] iob_rd,
    output reg         iob_we, output reg [10:0] iob_wa, output reg [31:0] iob_wd,
    // register file
    output reg  [5:0]  rf_ra, input wire [31:0] rf_rd,
    output reg         rf_we, output reg [5:0] rf_wa, output reg [31:0] rf_wd,
    // poly_ram: one read and one write port (bank selected by word parity)
    output reg         pr_en, output reg pr_bank, output reg [9:0] pr_addr,
    input  wire [23:0] pr_data,
    output reg         pw_en, output reg pw_bank, output reg [9:0] pw_addr,
    output reg  [23:0] pw_data
);
    localparam [1:0] K_UNPACK = 2'd0, K_PACK = 2'd1, K_M2P = 2'd2, K_P2M = 2'd3;
    localparam [11:0] Q = 12'd3329;

    reg        busy;
    reg [1:0]  kd;
    reg [3:0]  sl;
    reg [10:0] a0;
    reg [3:0]  d;              // coefficient width
    reg        cm;
    reg [2:0]  rs;
    wire       to_rf   = (kd == K_P2M);
    wire       from_rf = (kd == K_M2P);
    wire       unpack  = (kd == K_UNPACK) || (kd == K_M2P);
    wire [4:0] d2      = {d, 1'b0};

    // ---------------- shared bit buffer
    reg [63:0] bb;
    reg [6:0]  bc;

    // ================= UNPACK path
    reg  [9:0] u_issue;        // input words issued
    reg        u_pend;         // read in flight
    reg  [7:0] u_w;            // poly words written
    wire       u_take   = unpack && busy && (bc >= {2'd0, d2}) && (u_w != 8'd128);
    wire [6:0] bc_after = u_take ? (bc - {2'd0, d2}) : bc;
    wire       u_can    = unpack && busy && !u_pend && (u_issue < {d, 3'b000}) && (bc_after <= 7'd32);
    wire [11:0] u_mask  = (12'd1 << d) - 12'd1;
    wire [11:0] x0 = bb[11:0] & u_mask;
    wire [11:0] x1 = (bb >> d) & u_mask;
    function [11:0] decomp(input [11:0] y, input [3:0] dd);
        reg [23:0] t;
        begin
            if (dd == 4'd12) decomp = y;
            else begin
                t = y * 24'd3329 + (24'd1 << (dd - 4'd1));
                decomp = t >> dd;
            end
        end
    endfunction
    reg [31:0] u_rf_hold;
    reg        x_v;            // extracted pair waiting for decompress (timing stage)
    reg [11:0] x0_r, x1_r;
    reg [6:0]  xw_r;

    // ================= PACK path
    reg  [7:0]  p_rw;          // poly words read
    reg         p_v1, p_v2, p_v2b, p_v3, p_v4;  // valids: read data, reduc in, reduc stage, compressed pair, packed pair
    reg  [23:0] p_pair;        // (y1 << d) | y0, registered (timing)
    reg  [11:0] p_x0, p_x1;    // raw coefficients (stage after read)
    reg  [23:0] p_prod0, p_prod1;
    wire [11:0] q0, q1;
    reduc #(.STAGES(2)) u_rq0 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p_prod0), .out_valid(), .res(), .quo(q0), .in_ready());
    reduc #(.STAGES(2)) u_rq1 (.clk(clk), .rst(rst), .in_valid(1'b1), .prod(p_prod1), .out_valid(), .res(), .quo(q1), .in_ready());
    reg  [11:0] p_r0a, p_r1a, p_r0, p_r1;  // raw value delayed to match reduc (d = 12 path)
    reg  [9:0]  p_ow;          // output words emitted
    reg         c_v;           // compare pending
    reg  [31:0] c_word;
    wire [11:0] y0 = (d == 4'd12) ? p_r0 : (q0 & u_mask);
    wire [11:0] y1 = (d == 4'd12) ? p_r1 : (q1 & u_mask);
    wire [63:0] p_new = bb | ({40'd0, p_pair} << bc);
    wire [6:0]  p_bc  = bc + {2'd0, d2};

    always @(*) begin
        iob_re = 1'b0; iob_ra = a0 + u_issue;
        rf_ra  = {rs, u_issue[2:0]};
        pr_en  = 1'b0; pr_bank = ^p_rw[6:0]; pr_addr = {sl, p_rw[6:1]};
        if (u_can && !from_rf) iob_re = 1'b1;
        if (busy && !unpack && p_rw != 8'd128) pr_en = 1'b1;
        if (busy && !unpack && cm && p_v4 && p_bc >= 7'd32) begin
            iob_re = 1'b1; iob_ra = a0 + p_ow;           // fetch stored word to compare
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; done <= 1'b0; mismatch <= 1'b0; iob_we <= 1'b0; rf_we <= 1'b0;
            pw_en <= 1'b0; p_v1 <= 1'b0; p_v2 <= 1'b0; p_v2b <= 1'b0; p_v3 <= 1'b0; p_v4 <= 1'b0; c_v <= 1'b0; u_pend <= 1'b0;
        end else begin
            done <= 1'b0; mismatch <= 1'b0; iob_we <= 1'b0; rf_we <= 1'b0; pw_en <= 1'b0;
            if (start && !busy) begin
                busy <= 1'b1; kd <= kind; sl <= slot; a0 <= addr; cm <= cmp && (kind == K_PACK);
                rs <= rsel;
                d <= (kind == K_M2P || kind == K_P2M) ? 4'd1 :
                     (dsel == 2'd0) ? 4'd12 : (dsel == 2'd1) ? 4'd10 : 4'd4;
                bb <= 64'd0; bc <= 7'd0; u_issue <= 10'd0; u_pend <= 1'b0; u_w <= 8'd0; x_v <= 1'b0;
                p_rw <= 8'd0; p_v1 <= 1'b0; p_v2 <= 1'b0; p_v2b <= 1'b0; p_v3 <= 1'b0; p_v4 <= 1'b0; p_ow <= 10'd0; c_v <= 1'b0;
            end else if (busy && unpack) begin
                // ---- issue / receive input words
                u_pend <= u_can;
                if (u_can) begin
                    u_issue <= u_issue + 10'd1;
                    u_rf_hold <= rf_rd;
                end
                begin : up
                    reg [63:0] nb_; reg [6:0] nc_;
                    nb_ = u_take ? (bb >> d2) : bb;
                    nc_ = bc_after;
                    if (u_pend) begin
                        nb_ = nb_ | ({32'd0, (from_rf ? u_rf_hold : iob_rd)} << nc_);
                        nc_ = nc_ + 7'd32;
                    end
                    bb <= nb_; bc <= nc_;
                end
                x_v <= u_take;
                if (u_take) begin
                    x0_r <= x0; x1_r <= x1; xw_r <= u_w[6:0];
                    u_w <= u_w + 8'd1;
                end
                if (x_v) begin
                    pw_en <= 1'b1; pw_bank <= ^xw_r; pw_addr <= {sl, xw_r[6:1]};
                    pw_data <= {decomp(x1_r, d), decomp(x0_r, d)};
                end
                if (u_w == 8'd128 && !x_v) begin busy <= 1'b0; done <= 1'b1; end
            end else if (busy) begin
                // ---- PACK: read -> (compress) -> shift register -> emit
                if (pr_en) p_rw <= p_rw + 8'd1;
                p_v1 <= pr_en;
                if (p_v1) begin
                    p_prod0 <= ({12'd0, pr_data[11:0]} << d) + 24'd1664;
                    p_prod1 <= ({12'd0, pr_data[23:12]} << d) + 24'd1664;
                    p_x0 <= pr_data[11:0]; p_x1 <= pr_data[23:12];
                end
                p_v2  <= p_v1;
                p_v2b <= p_v2;
                p_v3  <= p_v2b;
                p_v4  <= p_v3;
                p_pair <= {12'd0, y1} << d | {12'd0, y0};
                p_r0a <= p_x0; p_r1a <= p_x1;
                p_r0  <= p_r0a; p_r1 <= p_r1a;
                if (p_v4) begin
                    if (p_bc >= 7'd32) begin
                        bb <= p_new >> 32; bc <= p_bc - 7'd32; p_ow <= p_ow + 10'd1;
                        if (cm) begin
                            c_word <= p_new[31:0];
                        end else if (to_rf) begin
                            rf_we <= 1'b1; rf_wa <= {rs, p_ow[2:0]}; rf_wd <= p_new[31:0];
                        end else begin
                            iob_we <= 1'b1; iob_wa <= a0 + p_ow; iob_wd <= p_new[31:0];
                        end
                    end else begin
                        bb <= p_new; bc <= p_bc;
                    end
                end
                c_v <= (p_v4 && p_bc >= 7'd32 && cm);
                if (c_v && (iob_rd != c_word)) mismatch <= 1'b1;
                if (p_ow == {d, 3'b000} && !c_v && !p_v1 && !p_v2 && !p_v2b && !p_v3 && !p_v4 && !iob_we && !rf_we) begin
                    busy <= 1'b0; done <= 1'b1;
                end
            end
        end
    end
endmodule

//=============================================================================
// kyber_core.v -- CPU-free Kyber768 (Round-3) KEM accelerator core.
//
// One start pulse runs a whole KeyGen / Encaps / Decaps. A small sequencer
// steps through macro-instructions in a ROM (rtl/kyber_prog_rom.vh, generated
// and KAT-verified by golden_py/kyber_prog.py). Each instruction starts one
// unit and waits for it:
//   poly_engine : NTT / INTT / point-wise MAC / add / sub  (butterfly_ntt x2,
//                 reduc.v, basemul_unit)
//   hash_unit   : SHA3-256/512, SHAKE256 KDF, uniform + CBD samplers
//   poly_io     : encode/decode + compress/decompress, FO compare
//   sequencer   : register / iobuf moves, FO key select
//
// Host interface: a 2048 x 32-bit I/O buffer (true dual port). The host
// writes inputs (seeds, pk, sk, ct) and reads outputs through port B while
// the core is idle. Word map: docs/INTERFACE_SPEC.md.
//=============================================================================
`timescale 1ns / 1ps
module kyber_core (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,          // 1-cycle pulse, ignored while busy
    input  wire [1:0]  op,             // 0 KeyGen, 1 Encaps, 2 Decaps
    output reg         busy,
    output reg         done,           // 1-cycle pulse
    output reg         fo_ok,          // Decaps: 1 = re-encryption matched
    output reg  [31:0] cycles,         // cycles of the last operation
    // host port to the I/O buffer (use only while !busy)
    input  wire [10:0] host_addr,
    input  wire        host_we,
    input  wire [31:0] host_wdata,
    output reg  [31:0] host_rdata
);
    `include "kyber_prog_rom.vh"
    localparam [4:0] O_END = 5'd0, O_HASH = 5'd1, O_SAMPA = 5'd2, O_SAMPC = 5'd3,
                     O_NTT = 5'd4, O_INTT = 5'd5, O_BMAC = 5'd6, O_ADD = 5'd7, O_SUB = 5'd8,
                     O_UNPACK = 5'd9, O_PACK = 5'd10, O_M2P = 5'd11, O_P2M = 5'd12,
                     O_I2R = 5'd13, O_R2I = 5'd14, O_ICOPY = 5'd15, O_CMOV = 5'd16,
                     O_CLRFO = 5'd17;

    // ------------------------------------------------------------ instruction
    reg  [71:0] ins;
    wire [4:0]  i_op    = ins[4:0];
    wire [3:0]  i_sa    = ins[8:5];
    wire [3:0]  i_sb    = ins[12:9];
    wire [3:0]  i_sd    = ins[16:13];
    wire [2:0]  i_ra    = ins[19:17];
    wire [2:0]  i_rb    = ins[22:20];
    wire [2:0]  i_rd    = ins[25:23];
    wire [10:0] i_addr  = ins[36:26];
    wire [10:0] i_addr2 = ins[47:37];
    wire [9:0]  i_n     = ins[57:48];
    wire [7:0]  i_imm   = ins[65:58];
    wire [5:0]  i_flags = ins[71:66];

    localparam [2:0] S_IDLE = 3'd0, S_FETCH = 3'd1, S_EXEC = 3'd2, S_WAIT = 3'd3, S_MOVE = 3'd4;
    reg  [2:0]  st;
    reg  [8:0]  pc;
    reg  [9:0]  mv_i;              // move counter

    wire        u_is_eng  = (i_op >= O_NTT) && (i_op <= O_SUB);
    wire        u_is_hash = (i_op == O_HASH) || (i_op == O_SAMPA) || (i_op == O_SAMPC);
    wire        u_is_io   = (i_op >= O_UNPACK) && (i_op <= O_P2M);
    reg         go;                // start pulse to the selected unit

    // ------------------------------------------------------------ register file 8 x 8 x 32
    reg  [31:0] rf [0:63];
    reg  [5:0]  rf_ra;
    wire [31:0] rf_rd = rf[rf_ra];
    reg         rf_we;  reg [5:0] rf_wa;  reg [31:0] rf_wd;
    always @(posedge clk) if (rf_we) rf[rf_wa] <= rf_wd;

    // ------------------------------------------------------------ I/O buffer (TDP)
    (* ram_style = "block" *) reg [31:0] iob [0:2047];
    reg         a_re;  reg [10:0] a_addr;  reg [31:0] a_rd;      // port A: core read
    reg         b_we;  reg [10:0] b_addr;  reg [31:0] b_wd;      // port B: core write / host
    always @(posedge clk) if (a_re) a_rd <= iob[a_addr];
    wire        b_we_eff   = busy ? b_we : host_we;
    wire [10:0] b_addr_eff = busy ? b_addr : host_addr;
    wire [31:0] b_wd_eff   = busy ? b_wd : host_wdata;
    always @(posedge clk) begin
        if (b_we_eff) iob[b_addr_eff] <= b_wd_eff;
        host_rdata <= iob[b_addr_eff];
    end

    // ------------------------------------------------------------ poly RAM
    reg         re0, re1, we0, we1;
    reg  [9:0]  ra0, ra1, wa0, wa1;
    reg  [23:0] wd0, wd1;
    wire [23:0] rd0, rd1;
    poly_ram u_ram (.clk(clk), .re0(re0), .ra0(ra0), .rd0(rd0), .we0(we0), .wa0(wa0), .wd0(wd0),
                    .re1(re1), .ra1(ra1), .rd1(rd1), .we1(we1), .wa1(wa1), .wd1(wd1));

    // ------------------------------------------------------------ units
    wire        e_busy, e_done, e_re0, e_re1, e_we0, e_we1;
    wire [9:0]  e_ra0, e_ra1, e_wa0, e_wa1;
    wire [23:0] e_wd0, e_wd1;
    wire [2:0]  e_op = (i_op == O_NTT) ? 3'd0 : (i_op == O_INTT) ? 3'd1 :
                       (i_op == O_BMAC) ? 3'd2 : (i_op == O_ADD) ? 3'd3 : 3'd4;
    poly_engine u_eng (.clk(clk), .rst(rst), .start(go && u_is_eng), .op(e_op),
        .sa(i_sa), .sb(i_sb), .sd(i_sd), .acc_en(i_flags[0]), .busy(e_busy), .done(e_done),
        .re0(e_re0), .ra0(e_ra0), .rd0(rd0), .re1(e_re1), .ra1(e_ra1), .rd1(rd1),
        .we0(e_we0), .wa0(e_wa0), .wd0(e_wd0), .we1(e_we1), .wa1(e_wa1), .wd1(e_wd1));

    wire        h_done, h_iob_re, h_rf_we, h_pw_en, h_pw_bank;
    wire [10:0] h_iob_ra;
    wire [5:0]  h_rf_ra, h_rf_wa;
    wire [31:0] h_rf_wd;
    wire [9:0]  h_pw_addr;
    wire [23:0] h_pw_data;
    wire [2:0]  h_kind = (i_op == O_SAMPA) ? 3'd3 : (i_op == O_SAMPC) ? 3'd4 : {1'b0, i_imm[1:0]};
    hash_unit u_hash (.clk(clk), .rst(rst), .start(go && u_is_hash), .kind(h_kind),
        .src(i_flags[1:0]), .addr(i_addr), .n(i_n), .ra(i_ra), .rb(i_rb), .rd(i_rd),
        .imm(i_imm), .sd(i_sd), .done(h_done),
        .iob_re(h_iob_re), .iob_ra(h_iob_ra), .iob_rd(a_rd),
        .rf_ra(h_rf_ra), .rf_rd(rf_rd), .rf_we(h_rf_we), .rf_wa(h_rf_wa), .rf_wd(h_rf_wd),
        .pw_en(h_pw_en), .pw_bank(h_pw_bank), .pw_addr(h_pw_addr), .pw_data(h_pw_data));

    wire        p_done, p_mis, p_iob_re, p_iob_we, p_rf_we, p_pr_en, p_pr_bank, p_pw_en, p_pw_bank;
    wire [10:0] p_iob_ra, p_iob_wa;
    wire [31:0] p_iob_wd, p_rf_wd;
    wire [5:0]  p_rf_ra, p_rf_wa;
    wire [9:0]  p_pr_addr, p_pw_addr;
    wire [23:0] p_pw_data;
    reg         p_pr_bank_d;
    wire [1:0]  p_kind = (i_op == O_UNPACK) ? 2'd0 : (i_op == O_PACK) ? 2'd1 :
                         (i_op == O_M2P) ? 2'd2 : 2'd3;
    poly_io u_io (.clk(clk), .rst(rst), .start(go && u_is_io), .kind(p_kind),
        .slot((i_op == O_UNPACK || i_op == O_M2P) ? i_sd : i_sa), .addr(i_addr),
        .dsel(i_flags[1:0]), .cmp(i_flags[2]), .rsel((i_op == O_M2P) ? i_ra : i_rd),
        .done(p_done), .mismatch(p_mis),
        .iob_re(p_iob_re), .iob_ra(p_iob_ra), .iob_rd(a_rd),
        .iob_we(p_iob_we), .iob_wa(p_iob_wa), .iob_wd(p_iob_wd),
        .rf_ra(p_rf_ra), .rf_rd(rf_rd), .rf_we(p_rf_we), .rf_wa(p_rf_wa), .rf_wd(p_rf_wd),
        .pr_en(p_pr_en), .pr_bank(p_pr_bank), .pr_addr(p_pr_addr),
        .pr_data(p_pr_bank_d ? rd1 : rd0),
        .pw_en(p_pw_en), .pw_bank(p_pw_bank), .pw_addr(p_pw_addr), .pw_data(p_pw_data));
    always @(posedge clk) p_pr_bank_d <= p_pr_bank;

    // ------------------------------------------------------------ port muxes
    reg  [5:0]  mv_rf_ra;
    reg         mv_a_re;  reg [10:0] mv_a_addr;
    always @(*) begin
        // poly RAM
        re0 = 1'b0; re1 = 1'b0; ra0 = 10'd0; ra1 = 10'd0;
        we0 = 1'b0; we1 = 1'b0; wa0 = 10'd0; wa1 = 10'd0; wd0 = 24'd0; wd1 = 24'd0;
        if (u_is_eng) begin
            re0 = e_re0; ra0 = e_ra0; re1 = e_re1; ra1 = e_ra1;
            we0 = e_we0; wa0 = e_wa0; wd0 = e_wd0; we1 = e_we1; wa1 = e_wa1; wd1 = e_wd1;
        end else if (u_is_hash) begin
            we0 = h_pw_en && !h_pw_bank; we1 = h_pw_en && h_pw_bank;
            wa0 = h_pw_addr; wa1 = h_pw_addr; wd0 = h_pw_data; wd1 = h_pw_data;
        end else if (u_is_io) begin
            re0 = p_pr_en && !p_pr_bank; re1 = p_pr_en && p_pr_bank;
            ra0 = p_pr_addr; ra1 = p_pr_addr;
            we0 = p_pw_en && !p_pw_bank; we1 = p_pw_en && p_pw_bank;
            wa0 = p_pw_addr; wa1 = p_pw_addr; wd0 = p_pw_data; wd1 = p_pw_data;
        end
        // register file read address
        rf_ra = u_is_hash ? h_rf_ra : u_is_io ? p_rf_ra : mv_rf_ra;
        // iobuf port A (reads)
        a_re = 1'b0; a_addr = 11'd0;
        if (u_is_hash)      begin a_re = h_iob_re; a_addr = h_iob_ra; end
        else if (u_is_io)   begin a_re = p_iob_re; a_addr = p_iob_ra; end
        else                begin a_re = mv_a_re;  a_addr = mv_a_addr; end
    end

    // ------------------------------------------------------------ sequencer
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; busy <= 1'b0; done <= 1'b0; fo_ok <= 1'b1; pc <= 9'd0; go <= 1'b0;
            cycles <= 32'd0; ins <= 72'd0; rf_we <= 1'b0; b_we <= 1'b0; mv_a_re <= 1'b0;
        end else begin
            done <= 1'b0; go <= 1'b0;
            rf_we <= 1'b0; b_we <= 1'b0; mv_a_re <= 1'b0;
            if (busy) cycles <= cycles + 32'd1;
            if (p_mis) fo_ok <= 1'b0;
            // unit write-backs into rf / iobuf (unit outputs are already registered)
            if (u_is_hash && h_rf_we) begin rf_we <= 1'b1; rf_wa <= h_rf_wa; rf_wd <= h_rf_wd; end
            if (u_is_io && p_rf_we)   begin rf_we <= 1'b1; rf_wa <= p_rf_wa; rf_wd <= p_rf_wd; end
            if (u_is_io && p_iob_we)  begin b_we <= 1'b1; b_addr <= p_iob_wa; b_wd <= p_iob_wd; end

            case (st)
            S_IDLE: if (start) begin
                busy <= 1'b1; cycles <= 32'd0;
                pc <= (op == 2'd0) ? PROG_KEYGEN : (op == 2'd1) ? PROG_ENCAPS : PROG_DECAPS;
                st <= S_FETCH;
            end
            S_FETCH: begin
                ins <= prog_rom(pc);
                st  <= S_EXEC;
            end
            S_EXEC: begin
                mv_i <= 10'd0;
                case (i_op)
                    O_END:   begin busy <= 1'b0; done <= 1'b1; st <= S_IDLE; end
                    O_CLRFO: begin fo_ok <= 1'b1; pc <= pc + 9'd1; st <= S_FETCH; end
                    O_I2R, O_R2I, O_ICOPY, O_CMOV: st <= S_MOVE;
                    default: begin go <= 1'b1; st <= S_WAIT; end
                endcase
            end
            S_WAIT: begin
                if ((u_is_eng && e_done) || (u_is_hash && h_done) || (u_is_io && p_done)) begin
                    pc <= pc + 9'd1; st <= S_FETCH;
                end
            end
            S_MOVE: begin
                mv_i <= mv_i + 10'd1;
                case (i_op)
                    O_I2R: begin              // read iob[addr+i], write rf next cycle
                        if (mv_i < 10'd8) begin mv_a_re <= 1'b1; mv_a_addr <= i_addr + mv_i[2:0]; end
                        if (mv_i >= 10'd2) begin
                            rf_we <= 1'b1; rf_wa <= {i_rd, mv_i[2:0] - 3'd2}; rf_wd <= a_rd;
                        end
                        if (mv_i == 10'd9) begin pc <= pc + 9'd1; st <= S_FETCH; end
                    end
                    O_R2I: begin
                        if (mv_i < 10'd8) begin
                            b_we <= 1'b1; b_addr <= i_addr + mv_i[2:0]; b_wd <= rf_rd;
                        end
                        if (mv_i == 10'd8) begin pc <= pc + 9'd1; st <= S_FETCH; end
                    end
                    O_ICOPY: begin
                        if (mv_i < i_n) begin mv_a_re <= 1'b1; mv_a_addr <= i_addr + mv_i; end
                        if (mv_i >= 10'd2) begin
                            b_we <= 1'b1; b_addr <= i_addr2 + mv_i - 10'd2; b_wd <= a_rd;
                        end
                        if (mv_i == i_n + 10'd1) begin pc <= pc + 9'd1; st <= S_FETCH; end
                    end
                    default: begin            // CMOV: if !fo_ok, rf[rd] = rf[ra]
                        if (mv_i < 10'd8 && !fo_ok) begin
                            rf_we <= 1'b1; rf_wa <= {i_rd, mv_i[2:0]}; rf_wd <= rf_rd;
                        end
                        if (mv_i == 10'd8) begin pc <= pc + 9'd1; st <= S_FETCH; end
                    end
                endcase
            end
            default: st <= S_IDLE;
            endcase
        end
    end

    // move-op register read address (combinational, current counter)
    always @(*) begin
        mv_rf_ra = (i_op == O_R2I || i_op == O_CMOV) ? {i_ra, mv_i[2:0]} : 6'd0;
    end
endmodule

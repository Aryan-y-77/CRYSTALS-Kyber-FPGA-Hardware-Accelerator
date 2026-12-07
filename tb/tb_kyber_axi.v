// tb_kyber_axi.v -- KAT through the AXI4-Lite wrapper only (as the ARM does it):
// write seeds, write CTRL, poll STATUS, read pk/sk/ct/ss from the window.
`timescale 1ns / 1ps
module tb_kyber_axi;
    localparam [13:0] CTRL = 14'h0000, STATUS = 14'h0004, CYC = 14'h0008, VER = 14'h000C, WIN = 14'h2000;
    localparam integer SEED_D = 0, SEED_Z = 8, SEED_M = 16, SS = 24, PK = 32, SK = 512, CT = 1280;
    reg clk = 0, rstn = 0;
    always #5 clk = ~clk;

    reg  [13:0] awaddr, araddr; reg awvalid, wvalid, bready, arvalid, rready;
    reg  [31:0] wdata;
    wire awready, wready, bvalid, arready, rvalid, irq;
    wire [1:0] bresp, rresp; wire [31:0] rdata;
    kyber_axi dut (.s_axi_aclk(clk), .s_axi_aresetn(rstn),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .irq_done(irq));

    // sample just after each rising edge so the slave's registered outputs are settled
    task axw(input [13:0] a, input [31:0] d);
        begin
            @(negedge clk); awaddr = a; wdata = d; awvalid = 1; wvalid = 1; bready = 1;
            @(posedge clk); #1;
            while (!(awready && wready)) begin @(posedge clk); #1; end
            awvalid = 0; wvalid = 0;
            while (!bvalid) begin @(posedge clk); #1; end
            @(posedge clk); #1; bready = 0;
        end
    endtask
    task axr(input [13:0] a, output [31:0] d);
        begin
            @(negedge clk); araddr = a; arvalid = 1; rready = 1;
            @(posedge clk); #1;
            while (!arready) begin @(posedge clk); #1; end
            arvalid = 0;
            while (!rvalid) begin @(posedge clk); #1; end
            d = rdata;
            @(posedge clk); #1; rready = 0;
        end
    endtask

    reg [31:0] v_d [0:7], v_z [0:7], v_m [0:7], v_ss [0:7], v_rj [0:7];
    reg [31:0] v_pk [0:295], v_sk [0:599], v_ct [0:271];
    reg [31:0] x;
    integer fd, r, nk, cnt, i, errors;

    task op_run(input [1:0] o);
        begin
            axw(CTRL, {29'd0, o, 1'b1});
            x = 1; while (x[0] || !x[1]) axr(STATUS, x);
        end
    endtask
    task chk(input integer base, input integer n, input integer which, input [8*8-1:0] name);
        integer j, nb; reg [31:0] ex;
        begin
            nb = 0;
            for (j = 0; j < n; j = j + 1) begin
                axr(WIN + 4 * (base + j), x);
                case (which) 0: ex = v_pk[j]; 1: ex = v_sk[j]; 2: ex = v_ct[j]; default: ex = v_ss[j]; endcase
                if (x !== ex) nb = nb + 1;
            end
            if (nb) begin errors = errors + 1; $display("  FAIL %0s (%0d words)", name, nb); end
        end
    endtask

    initial begin
        errors = 0; awvalid = 0; wvalid = 0; bready = 0; arvalid = 0; rready = 0;
        awaddr = 0; araddr = 0; wdata = 0;
        fd = $fopen("vectors/kat.txt", "r");
        r = $fscanf(fd, "%d", nk); r = $fscanf(fd, "%d", cnt);
        for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_d[i]);
        for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_z[i]);
        for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_m[i]);
        for (i = 0; i < 296; i = i + 1) r = $fscanf(fd, "%h", v_pk[i]);
        for (i = 0; i < 600; i = i + 1) r = $fscanf(fd, "%h", v_sk[i]);
        for (i = 0; i < 272; i = i + 1) r = $fscanf(fd, "%h", v_ct[i]);
        for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_ss[i]);
        repeat (5) @(negedge clk); rstn = 1;

        axr(VER, x);
        if (x !== 32'h4B590301) begin errors = errors + 1; $display("  FAIL VERSION %h", x); end
        for (i = 0; i < 8; i = i + 1) begin axw(WIN + 4 * (SEED_D + i), v_d[i]); axw(WIN + 4 * (SEED_Z + i), v_z[i]); end
        op_run(2'd0);  axr(CYC, x); $display("  KeyGen  %0d cycles", x);
        chk(PK, 296, 0, "pk"); chk(SK, 600, 1, "sk");
        for (i = 0; i < 8; i = i + 1) axw(WIN + 4 * (SEED_M + i), v_m[i]);
        op_run(2'd1);  axr(CYC, x); $display("  Encaps  %0d cycles", x);
        chk(CT, 272, 2, "ct"); chk(SS, 8, 3, "ss(enc)");
        for (i = 0; i < 8; i = i + 1) axw(WIN + 4 * (SS + i), 32'd0);
        op_run(2'd2);  axr(CYC, x); $display("  Decaps  %0d cycles", x);
        chk(SS, 8, 3, "ss(dec)");
        axr(STATUS, x);
        if (!x[2]) begin errors = errors + 1; $display("  FAIL FO_OK = 0"); end
        if (errors == 0) $display("KYBER AXI: PASS (KAT %0d via AXI4-Lite)", cnt);
        else             $display("KYBER AXI: %0d FAILURES", errors);
        $finish;
    end
endmodule

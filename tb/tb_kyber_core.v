// tb_kyber_core.v -- full Kyber768 KEM on kyber_core vs official Round-3 KATs.
// Everything goes through the host port of the I/O buffer, exactly as the
// ARM will do it: write inputs, pulse start, wait for done, read outputs.
// Per KAT: KeyGen (pk, sk), Encaps (ct, ss), Decaps (ss, fo_ok = 1),
// Decaps of a tampered ct (implicit reject key, fo_ok = 0).
`timescale 1ns / 1ps
module tb_kyber_core;
    localparam [10:0] SEED_D = 11'h000, SEED_Z = 11'h008, SEED_M = 11'h010, SS = 11'h018,
                      PK = 11'h020, SK = 11'h200, CT = 11'h500;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;                       // 100 MHz

    reg         start; reg [1:0] op;
    wire        busy, done, fo_ok;
    wire [31:0] cycles;
    reg  [10:0] haddr; reg hwe; reg [31:0] hwd;
    wire [31:0] hrd;
    kyber_core dut (.clk(clk), .rst(rst), .start(start), .op(op), .busy(busy), .done(done),
        .fo_ok(fo_ok), .cycles(cycles), .host_addr(haddr), .host_we(hwe),
        .host_wdata(hwd), .host_rdata(hrd));

    reg [31:0] v_d [0:7], v_z [0:7], v_m [0:7], v_ss [0:7], v_rj [0:7];
    reg [31:0] v_pk [0:295], v_sk [0:599], v_ct [0:271];
    integer fd, r, nk, k, cnt, i, errors, bad;
    integer cyc_kg, cyc_en, cyc_de, cyc_rj;

    task hwrite(input [10:0] a, input [31:0] d);
        begin @(negedge clk); haddr = a; hwe = 1; hwd = d; @(negedge clk); hwe = 0; end
    endtask
    task hread(input [10:0] a, output [31:0] d);
        begin @(negedge clk); haddr = a; hwe = 0; @(negedge clk); d = hrd; end
    endtask
    task run(input [1:0] o, output integer cyc);
        begin
            @(negedge clk); op = o; start = 1; @(negedge clk); start = 0;
            while (!done) @(negedge clk);
            cyc = cycles;
        end
    endtask
    task cmp(input [10:0] base, input integer n, input integer which, input [8*12-1:0] name);
        reg [31:0] got, ex; integer j, nb;
        begin
            nb = 0;
            for (j = 0; j < n; j = j + 1) begin
                hread(base + j, got);
                case (which)
                    0: ex = v_pk[j]; 1: ex = v_sk[j]; 2: ex = v_ct[j]; 3: ex = v_ss[j]; default: ex = v_rj[j];
                endcase
                if (got !== ex) begin
                    nb = nb + 1;
                    if (nb <= 2) $display("    %0s word %0d: got %h exp %h", name, j, got, ex);
                end
            end
            if (nb) begin bad = bad + 1; $display("  FAIL %0s (%0d words differ)", name, nb); end
        end
    endtask

    initial begin
        errors = 0; start = 0; op = 0; haddr = 0; hwe = 0; hwd = 0;
        fd = $fopen("vectors/kat.txt", "r");
        if (fd == 0) begin $display("ERROR: run golden_py/gen_vectors.py first"); $finish; end
        r = $fscanf(fd, "%d", nk);
        repeat (4) @(negedge clk); rst = 0;
        for (k = 0; k < nk; k = k + 1) begin
            r = $fscanf(fd, "%d", cnt);
            for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_d[i]);
            for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_z[i]);
            for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_m[i]);
            for (i = 0; i < 296; i = i + 1) r = $fscanf(fd, "%h", v_pk[i]);
            for (i = 0; i < 600; i = i + 1) r = $fscanf(fd, "%h", v_sk[i]);
            for (i = 0; i < 272; i = i + 1) r = $fscanf(fd, "%h", v_ct[i]);
            for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_ss[i]);
            for (i = 0; i < 8; i = i + 1)   r = $fscanf(fd, "%h", v_rj[i]);
            bad = 0;
            // ---- KeyGen
            for (i = 0; i < 8; i = i + 1) begin hwrite(SEED_D + i, v_d[i]); hwrite(SEED_Z + i, v_z[i]); end
            run(2'd0, cyc_kg);
            cmp(PK, 296, 0, "pk"); cmp(SK, 600, 1, "sk");
            // ---- Encaps (uses the pk just produced in the PK region)
            for (i = 0; i < 8; i = i + 1) hwrite(SEED_M + i, v_m[i]);
            run(2'd1, cyc_en);
            cmp(CT, 272, 2, "ct"); cmp(SS, 8, 3, "ss(enc)");
            // ---- Decaps (sk and ct already in place)
            for (i = 0; i < 8; i = i + 1) hwrite(SS + i, 32'd0);
            run(2'd2, cyc_de);
            cmp(SS, 8, 3, "ss(dec)");
            if (fo_ok !== 1'b1) begin bad = bad + 1; $display("  FAIL fo_ok=0 on valid ct"); end
            // ---- Decaps with tampered ct: byte 100 bit 4 -> word 25 bit 4
            hwrite(CT + 25, v_ct[25] ^ 32'h0000_0010);
            run(2'd2, cyc_rj);
            cmp(SS, 8, 4, "ss(reject)");
            if (fo_ok !== 1'b0) begin bad = bad + 1; $display("  FAIL fo_ok=1 on tampered ct"); end
            hwrite(CT + 25, v_ct[25]);
            $display("KAT %0d: %s  cycles KeyGen %0d  Encaps %0d  Decaps %0d  Decaps(reject) %0d",
                     cnt, bad ? "FAIL" : "PASS", cyc_kg, cyc_en, cyc_de, cyc_rj);
            if (bad) errors = errors + 1;
        end
        if (errors == 0) $display("KYBER CORE: ALL %0d KATs PASS", nk);
        else             $display("KYBER CORE: %0d of %0d KATs FAIL", errors, nk);
        $finish;
    end
endmodule

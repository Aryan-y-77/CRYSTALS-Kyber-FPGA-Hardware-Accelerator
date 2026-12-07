// tb_poly_engine.v -- poly_engine + poly_ram vs Python golden results.
`timescale 1ns / 1ps
module tb_poly_engine;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg        start; reg [2:0] op; reg [3:0] sa, sb, sd; reg acc;
    wire       busy, done;
    wire       re0, re1, we0, we1;
    wire [9:0] ra0, ra1, wa0, wa1;
    wire [23:0] rd0, rd1, wd0, wd1;

    poly_engine eng (.clk(clk), .rst(rst), .start(start), .op(op), .sa(sa), .sb(sb),
        .sd(sd), .acc_en(acc), .busy(busy), .done(done),
        .re0(re0), .ra0(ra0), .rd0(rd0), .re1(re1), .ra1(ra1), .rd1(rd1),
        .we0(we0), .wa0(wa0), .wd0(wd0), .we1(we1), .wa1(wa1), .wd1(wd1));
    poly_ram ram (.clk(clk), .re0(re0), .ra0(ra0), .rd0(rd0), .we0(we0), .wa0(wa0), .wd0(wd0),
        .re1(re1), .ra1(ra1), .rd1(rd1), .we1(we1), .wa1(wa1), .wd1(wd1));

    reg [23:0] tmp [0:127];
    reg [23:0] expv [0:127];
    integer errors = 0, i, t0, cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    function [9:0] laddr(input [3:0] slot, input [6:0] w); laddr = {slot, w[6:1]}; endfunction

    task load(input [8*64-1:0] fname, input [3:0] slot);
        begin
            $readmemh(fname, tmp);
            for (i = 0; i < 128; i = i + 1)
                if (^i[6:0]) ram.bank1[laddr(slot, i)] = tmp[i];
                else         ram.bank0[laddr(slot, i)] = tmp[i];
        end
    endtask

    task check(input [8*64-1:0] fname, input [3:0] slot, input [8*24-1:0] name);
        reg [23:0] got; integer bad;
        begin
            $readmemh(fname, expv); bad = 0;
            for (i = 0; i < 128; i = i + 1) begin
                got = (^i[6:0]) ? ram.bank1[laddr(slot, i)] : ram.bank0[laddr(slot, i)];
                if (got !== expv[i]) begin
                    bad = bad + 1;
                    if (bad <= 3) $display("  %0s word %0d: got %h exp %h", name, i, got, expv[i]);
                end
            end
            if (bad) errors = errors + 1;
            $display("%s %0s", bad ? "FAIL" : "PASS", name);
        end
    endtask

    task run(input [2:0] o, input [3:0] a, input [3:0] b, input [3:0] d, input ac, input [8*24-1:0] name);
        begin
            @(negedge clk); op = o; sa = a; sb = b; sd = d; acc = ac; start = 1; t0 = cyc;
            @(negedge clk); start = 0;
            while (!done) @(negedge clk);
            $display("  %0s : %0d cycles", name, cyc - t0);
        end
    endtask

    initial begin
        start = 0; op = 0; sa = 0; sb = 0; sd = 0; acc = 0;
        load("vectors/eng_a.hex", 1); load("vectors/eng_b.hex", 2);
        load("vectors/eng_c.hex", 3); load("vectors/eng_a.hex", 4);
        load("vectors/eng_b.hex", 5); load("vectors/eng_c.hex", 7);
        repeat (3) @(negedge clk); rst = 0;

        run(3'd2, 1, 2, 6, 0, "BMAC a*b");          check("vectors/eng_bmac_ab.hex", 6, "BMAC (no acc)");
        run(3'd2, 1, 2, 7, 1, "BMAC c+a*b");        check("vectors/eng_bmacc_abc.hex", 7, "BMAC (acc)");
        run(3'd3, 1, 2, 8, 0, "ADD");               check("vectors/eng_add_ab.hex", 8, "ADD");
        run(3'd4, 1, 2, 9, 0, "SUB");               check("vectors/eng_sub_ab.hex", 9, "SUB");
        run(3'd3, 4, 5, 4, 0, "ADD in place");      check("vectors/eng_add_ab.hex", 4, "ADD in place");
        run(3'd0, 1, 0, 0, 0, "NTT");               check("vectors/eng_ntt_a.hex", 1, "NTT");
        run(3'd1, 2, 0, 0, 0, "INTT");              check("vectors/eng_intt_b.hex", 2, "INTT");
        run(3'd0, 3, 0, 0, 0, "NTT (round trip)");
        run(3'd1, 3, 0, 0, 0, "INTT (round trip)"); check("vectors/eng_c.hex", 3, "INTT(NTT(c)) == c");
        if (errors == 0) $display("POLY ENGINE: ALL PASS");
        else             $display("POLY ENGINE: %0d FAILURES", errors);
        $finish;
    end
endmodule

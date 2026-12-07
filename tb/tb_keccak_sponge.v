// tb_keccak_sponge.v -- keccak_sponge vs Python hashlib (SHA3-256/512, SHAKE128/256)
`timescale 1ns / 1ps
module tb_keccak_sponge;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg start, stop, in_valid, in_last, out_ready;
    reg [1:0] mode; reg [31:0] in_data; reg [2:0] in_nbytes;
    wire in_ready, out_valid, idle; wire [31:0] out_data;
    keccak_sponge dut (.clk(clk), .rst(rst), .start(start), .mode(mode), .stop(stop),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data), .in_last(in_last),
        .in_nbytes(in_nbytes), .out_valid(out_valid), .out_ready(out_ready),
        .out_data(out_data), .idle(idle));

    integer fd, ncase, c, r, m, nw, nb, no, i, errors, bad;
    reg [31:0] msg [0:1023];
    reg [31:0] exp [0:255];
    initial begin
        errors = 0; start = 0; stop = 0; in_valid = 0; in_last = 0; out_ready = 0;
        mode = 0; in_data = 0; in_nbytes = 4;
        fd = $fopen("vectors/sponge.txt", "r");
        r = $fscanf(fd, "%d\n", ncase);
        repeat (2) @(negedge clk); rst = 0;
        for (c = 0; c < ncase; c = c + 1) begin
            r = $fscanf(fd, "%d %d %d %d", m, nw, nb, no);
            for (i = 0; i < nw; i = i + 1) r = $fscanf(fd, "%h", msg[i]);
            for (i = 0; i < no; i = i + 1) r = $fscanf(fd, "%h", exp[i]);
            @(negedge clk); start = 1; mode = m; @(negedge clk); start = 0;
            for (i = 0; i < nw; i = i + 1) begin
                in_valid = 1; in_data = msg[i]; in_last = (i == nw - 1); in_nbytes = (i == nw - 1) ? nb : 4;
                @(posedge clk); while (!in_ready) @(posedge clk);
                @(negedge clk);
            end
            in_valid = 0; in_last = 0;
            bad = 0; i = 0; out_ready = 1;
            while (i < no) begin
                @(posedge clk);
                if (out_valid) begin
                    if (out_data !== exp[i]) bad = bad + 1;
                    i = i + 1;
                end
            end
            @(negedge clk); out_ready = 0; stop = 1; @(negedge clk); stop = 0;
            if (bad) begin errors = errors + 1; $display("FAIL case %0d mode %0d nw %0d nb %0d", c, m, nw, nb); end
        end
        if (errors == 0) $display("KECCAK SPONGE: PASS (%0d messages, all 4 modes)", ncase);
        else $display("KECCAK SPONGE: %0d FAILURES", errors);
        $finish;
    end
endmodule

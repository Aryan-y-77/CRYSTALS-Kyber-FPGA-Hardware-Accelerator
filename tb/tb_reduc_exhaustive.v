// tb_reduc_exhaustive.v -- reduc.v checked for EVERY product 0 .. 3328^2
// (11,075,585 inputs), one per cycle, res and quo vs simulator % and /.
`timescale 1ns / 1ps
module tb_reduc_exhaustive;
    parameter integer STAGES = 2;
    localparam integer MAXP = 3328 * 3328;
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg  [23:0] prod;
    reg         iv;
    wire        ov;
    wire [11:0] res, quo;
    reduc #(.STAGES(STAGES)) dut (.clk(clk), .rst(rst), .in_valid(iv), .prod(prod),
               .out_valid(ov), .res(res), .quo(quo), .in_ready());

    integer p, exp_p, errors;
    initial begin
        errors = 0; iv = 0; prod = 0; exp_p = 0;
        repeat (2) @(negedge clk); rst = 0;
        for (p = 0; p <= MAXP; p = p + 1) begin
            @(negedge clk); iv = 1; prod = p;
        end
        @(negedge clk); iv = 0;
        repeat (3) @(negedge clk);          // drain (latency 1 or 2)
        if (exp_p != MAXP + 1) begin $display("FAIL: saw %0d outputs", exp_p); errors = errors + 1; end
        if (errors == 0) $display("REDUC EXHAUSTIVE: PASS (%0d products, res and quo exact, STAGES=%0d)", exp_p, STAGES);
        else             $display("REDUC EXHAUSTIVE: FAIL (%0d errors)", errors);
        $finish;
    end
    always @(posedge clk) if (!rst && ov) begin
        if (res !== (exp_p % 3329) || quo !== (exp_p / 3329)) begin
            errors = errors + 1;
            if (errors <= 5) $display("FAIL prod=%0d res=%0d quo=%0d", exp_p, res, quo);
        end
        exp_p = exp_p + 1;
    end
endmodule

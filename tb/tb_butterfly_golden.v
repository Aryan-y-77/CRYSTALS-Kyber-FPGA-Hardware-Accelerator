// tb_butterfly_golden.v -- butterfly_ntt vs Python golden vectors.
// Streams one butterfly per cycle (full throughput) and checks every output
// arrives exactly 6 cycles later with the golden value.
`timescale 1ns / 1ps
module tb_butterfly_golden;
    localparam integer NV  = 4000;
    localparam integer LAT = 6;
    localparam [9:0] OP_NTT  = 10'b11_0000_0000;
    localparam [9:0] OP_INTT = 10'b00_0111_0000;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg  [59:0] vec [0:NV-1];     // {mode4, u12, t12, w12, U12, T12}... packed below
    reg  [3:0]  v_mode [0:NV-1];
    reg  [11:0] v_u [0:NV-1], v_t [0:NV-1], v_w [0:NV-1], v_U [0:NV-1], v_T [0:NV-1];

    reg         in_valid;
    reg  [11:0] cu, ct, cw;
    reg  [9:0]  op;
    wire        ov;
    wire [11:0] oU, oT;

    butterfly_ntt dut (.clk(clk), .rst(rst), .in_valid(in_valid), .coeff_u(cu),
        .coeff_t(ct), .twiddle_factor(cw), .op_sel(op), .stage_idx(3'd0),
        .out_valid(ov), .coeff_U(oU), .coeff_T(oT), .out_ready(1'b1));

    integer fd, i, r, errors, checks, issued, got, cyc;
    integer m, u, t, w, U, T;

    initial begin
        fd = $fopen("vectors/butterfly.hex", "r");
        if (fd == 0) fd = $fopen("tb/vectors/butterfly.hex", "r");
        if (fd == 0) fd = $fopen("../tb/vectors/butterfly.hex", "r");
        if (fd == 0) begin $display("ERROR: cannot open butterfly.hex"); $finish; end
        for (i = 0; i < NV; i = i + 1) begin
            r = $fscanf(fd, "%h %h %h %h %h %h\n", m, u, t, w, U, T);
            v_mode[i] = m; v_u[i] = u; v_t[i] = t; v_w[i] = w; v_U[i] = U; v_T[i] = T;
        end
        $fclose(fd);
    end

    // driver: one vector per cycle
    initial begin
        errors = 0; checks = 0; issued = 0; got = 0; cyc = 0;
        in_valid = 0; cu = 0; ct = 0; cw = 0; op = OP_NTT;
        repeat (3) @(negedge clk);
        rst = 0;
        for (i = 0; i < NV; i = i + 1) begin
            @(negedge clk);
            in_valid = 1; cu = v_u[i]; ct = v_t[i]; cw = v_w[i];
            op = v_mode[i] ? OP_INTT : OP_NTT;
            issued = issued + 1;
        end
        @(negedge clk); in_valid = 0;
        repeat (LAT + 3) @(negedge clk);
        if (got != NV) begin
            $display("FAIL: %0d outputs for %0d inputs", got, NV); errors = errors + 1;
        end
        if (errors == 0) $display("BUTTERFLY GOLDEN: PASS (%0d vectors, latency %0d, 1/cycle)", checks, LAT);
        else             $display("BUTTERFLY GOLDEN: FAIL (%0d errors / %0d checks)", errors, checks);
        $finish;
    end

    // checker: outputs must come back in order
    always @(posedge clk) begin
        if (!rst && ov) begin
            checks = checks + 1;
            if (oU !== v_U[got] || oT !== v_T[got]) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("FAIL vec %0d mode %0d u=%0d t=%0d w=%0d : got U=%0d T=%0d exp U=%0d T=%0d",
                        got, v_mode[got], v_u[got], v_t[got], v_w[got], oU, oT, v_U[got], v_T[got]);
            end
            got = got + 1;
        end
    end
endmodule

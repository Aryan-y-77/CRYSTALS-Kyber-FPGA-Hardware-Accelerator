//-----------------------------------------------------------------------------
// reduc.v -- Barrett reduction mod q = 3329 (shift-add, mu = 5040 = 2^12+2^10-2^6-2^4)
// res = prod mod q, quo = floor(prod / q), exact for prod <= 3328^2.
// Parameter STAGES (added during integration, timing fix):
//   1 : original single-cycle version (latency 1) -- ~12 ns path, ~82 MHz on 7020
//   2 : register after the quotient estimate / difference (latency 2) -> 100 MHz+
// Default 1 keeps the original behaviour and its testbench; the integrated
// core instantiates STAGES = 2.
//-----------------------------------------------------------------------------
module reduc #(
    parameter integer STAGES = 1
) (
    input wire clk,
    input wire rst,
    input wire in_valid,
    input wire [23:0] prod,
    output reg out_valid,
    output reg [11:0] res,
    output reg [11:0] quo,
    output wire in_ready
);

// quotient approximation
wire [11:0] t0 = prod[23:12];
wire [11:0] t1 = {2'b00, prod[23:14]};
wire [11:0] t2 = {6'b000000, prod[23:18]};
wire [11:0] t3 = {8'b00000000, prod[23:20]};
reg  [11:0] quo_approx;

always@(*)begin
    quo_approx = t0 + t1 - t2 - t3;
end

// difference 15-bit signed exact
wire [14:0] x15 = {3'b000, quo_approx};
wire [14:0] qprod = (x15 << 11) + (x15 << 10) + (x15 << 8) + x15;
reg signed [14:0] diff;
always@(*) begin
    diff = prod[14:0] - qprod;
end

// optional pipeline register between estimate and correction
reg  [11:0]       qa_r;
reg  signed [14:0] diff_r;
reg               v_r;
always @(posedge clk) begin
    if (rst) begin
        qa_r <= 12'd0; diff_r <= 15'sd0; v_r <= 1'b0;
    end else begin
        v_r <= in_valid;
        if (in_valid) begin qa_r <= quo_approx; diff_r <= diff; end
    end
end
wire        [11:0] qa_s   = (STAGES == 2) ? qa_r   : quo_approx;
wire signed [14:0] diff_s = (STAGES == 2) ? diff_r : diff;
wire               v_s    = (STAGES == 2) ? v_r    : in_valid;

// switch correction
reg signed [14:0] qmux;
reg [11:0] quo_corr;

always @(*)begin
    case (diff_s[14:12])
        3'b000 : begin qmux =  15'sd0;     quo_corr = qa_s;           end 
        3'b001:  begin qmux = -15'sd3329;  quo_corr = qa_s + 12'd1;   end
        3'b101:  begin qmux =  15'sd9987;  quo_corr = qa_s - 12'd3;   end
        3'b110:  begin qmux =  15'sd9987;  quo_corr = qa_s - 12'd3;   end
        3'b111:  begin qmux =  15'sd6658;  quo_corr = qa_s - 12'd2;   end
        default: begin qmux =  15'sd0;     quo_corr = qa_s;           end
    endcase
end

reg [14:0] sum15;
reg [13:0] res_comb;
always @(*) begin
    sum15 = diff_s + qmux;
    res_comb = sum15[13:0];
end

// final single-subtract guard
reg [13:0] res_final;
reg [11:0] quo_final;
always @(*) begin
    if (res_comb >= 14'd3329) begin
        res_final = res_comb - 14'd3329;
        quo_final = quo_corr + 12'd1;
    end else begin
        res_final = res_comb;
        quo_final = quo_corr;
    end
end

// output registration
always @(posedge clk) begin
    if (rst) begin
        out_valid <= 1'b0;
        res <= 12'b0;
        quo <= 12'b0;
    end else begin
        out_valid <= v_s;
        if (v_s) begin
            res <= res_final[11:0];
            quo <= quo_final[11:0];
        end
    end
end

assign in_ready = 1'b1;

endmodule
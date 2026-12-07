//=============================================================================
// kyber_axi.v -- AXI4-Lite slave wrapper around kyber_core for the Zynq PS.
// Byte address map (see docs/INTERFACE_SPEC.md):
//   0x0000 CTRL    W   bit0 START (self-clearing), bits[2:1] OP (0 KeyGen,
//                      1 Encaps, 2 Decaps)
//   0x0004 STATUS  R   bit0 BUSY, bit1 DONE (sticky, cleared by START),
//                      bit2 FO_OK (valid after Decaps)
//   0x0008 CYCLES  R   clock cycles of the last operation (PL cycle counter)
//   0x000C VERSION R   0x4B590301  ("KY", Round-3, interface v1)
//   0x2000-0x3FFF  RW  I/O buffer, 2048 x 32-bit words (word i at 0x2000+4i)
// The I/O buffer must only be accessed while BUSY = 0 (writes during BUSY
// are ignored, reads return undefined data).
//=============================================================================
`timescale 1ns / 1ps
module kyber_axi #(
    parameter integer ADDR_W = 14
) (
    input  wire              s_axi_aclk,
    input  wire              s_axi_aresetn,
    input  wire [ADDR_W-1:0] s_axi_awaddr,
    input  wire              s_axi_awvalid,
    output reg               s_axi_awready,
    input  wire [31:0]       s_axi_wdata,
    input  wire [3:0]        s_axi_wstrb,
    input  wire              s_axi_wvalid,
    output reg               s_axi_wready,
    output reg  [1:0]        s_axi_bresp,
    output reg               s_axi_bvalid,
    input  wire              s_axi_bready,
    input  wire [ADDR_W-1:0] s_axi_araddr,
    input  wire              s_axi_arvalid,
    output reg               s_axi_arready,
    output reg  [31:0]       s_axi_rdata,
    output reg  [1:0]        s_axi_rresp,
    output reg               s_axi_rvalid,
    input  wire              s_axi_rready,
    output wire              irq_done           // level: DONE flag (optional)
);
    wire clk = s_axi_aclk;
    wire rst = ~s_axi_aresetn;

    reg         start;  reg [1:0] op;
    wire        busy, done, fo_ok;
    wire [31:0] cycles, host_rdata;
    reg  [10:0] host_addr;  reg host_we;  reg [31:0] host_wdata;
    reg         done_flag;

    kyber_core u_core (.clk(clk), .rst(rst), .start(start), .op(op), .busy(busy), .done(done),
        .fo_ok(fo_ok), .cycles(cycles), .host_addr(host_addr), .host_we(host_we),
        .host_wdata(host_wdata), .host_rdata(host_rdata));

    assign irq_done = done_flag;

    localparam [2:0] A_IDLE = 3'd0, A_WRESP = 3'd1, A_RD1 = 3'd2, A_RD2 = 3'd3, A_RRESP = 3'd4;
    reg [2:0]        ast;
    reg [ADDR_W-1:0] raddr;

    always @(posedge clk) begin
        if (rst) begin
            ast <= A_IDLE; s_axi_awready <= 1'b0; s_axi_wready <= 1'b0; s_axi_bvalid <= 1'b0;
            s_axi_arready <= 1'b0; s_axi_rvalid <= 1'b0; s_axi_bresp <= 2'b00; s_axi_rresp <= 2'b00;
            s_axi_rdata <= 32'd0; start <= 1'b0; op <= 2'd0; host_we <= 1'b0; host_addr <= 11'd0;
            host_wdata <= 32'd0; done_flag <= 1'b0;
        end else begin
            start <= 1'b0; host_we <= 1'b0;
            s_axi_awready <= 1'b0; s_axi_wready <= 1'b0; s_axi_arready <= 1'b0;
            if (done) done_flag <= 1'b1;
            case (ast)
            A_IDLE: begin
                if (s_axi_awvalid && s_axi_wvalid) begin
                    s_axi_awready <= 1'b1; s_axi_wready <= 1'b1;
                    if (s_axi_awaddr[ADDR_W-1]) begin              // I/O buffer window
                        host_addr <= s_axi_awaddr[12:2];
                        host_wdata <= s_axi_wdata;
                        host_we <= !busy;
                    end else if (s_axi_awaddr[ADDR_W-2:2] == 0) begin   // CTRL
                        if (s_axi_wdata[0] && !busy) begin
                            start <= 1'b1; op <= s_axi_wdata[2:1]; done_flag <= 1'b0;
                        end
                    end
                    s_axi_bvalid <= 1'b1; s_axi_bresp <= 2'b00;
                    ast <= A_WRESP;
                end else if (s_axi_arvalid) begin
                    s_axi_arready <= 1'b1;
                    raddr <= s_axi_araddr;
                    host_addr <= s_axi_araddr[12:2];
                    ast <= A_RD1;
                end
            end
            A_WRESP: if (s_axi_bready) begin s_axi_bvalid <= 1'b0; ast <= A_IDLE; end
            A_RD1:   ast <= A_RD2;                                    // BRAM read latency
            A_RD2: begin
                if (raddr[ADDR_W-1]) s_axi_rdata <= host_rdata;
                else case (raddr[3:2])
                    2'd0: s_axi_rdata <= {29'd0, op, 1'b0};
                    2'd1: s_axi_rdata <= {29'd0, fo_ok, done_flag, busy};
                    2'd2: s_axi_rdata <= cycles;
                    default: s_axi_rdata <= 32'h4B59_0301;
                endcase
                s_axi_rvalid <= 1'b1; s_axi_rresp <= 2'b00;
                ast <= A_RRESP;
            end
            A_RRESP: if (s_axi_rready) begin s_axi_rvalid <= 1'b0; ast <= A_IDLE; end
            default: ast <= A_IDLE;
            endcase
        end
    end
endmodule

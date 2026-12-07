# Clock for out-of-context build of kyber_axi (accelerator alone, no PS).
# 10 ns = 100 MHz (ZedBoard FCLK0). Paper target 161 MHz = 6.2 ns.
create_clock -period 10.000 -name clk [get_ports s_axi_aclk]

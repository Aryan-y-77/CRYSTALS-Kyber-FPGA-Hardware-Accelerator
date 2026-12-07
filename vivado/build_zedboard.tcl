# ZedBoard system: Zynq PS7 (board preset) + kyber_axi on M_AXI_GP0, FCLK0 = 100 MHz.
# Builds the bitstream and exports an .xsa for Vitis (bare-metal host app).
#   vivado -mode batch -source vivado\build_zedboard.tcl
# NOTE: written for Vivado 2026.1 but NOT yet run by us -- first run may need
# small fixes (board-part version, IP version strings). Paste errors back.

set root [file normalize [file join [file dirname [info script]] ..]]
set proj [file join $root vivado build zed_proj]
set part xc7z020clg484-1

create_project kyber_zed $proj -part $part -force
set bp [lindex [lsort [get_board_parts -quiet *zedboard*]] end]
if {$bp ne ""} { set_property board_part $bp [current_project] } else {
    puts "WARNING: ZedBoard board files not found; PS7 presets will be generic"
}

add_files [list \
    $root/Barret-Reduction/reduc.v $root/Butterfly.v \
    $root/rtl/basemul_unit.v $root/rtl/poly_ram.v $root/rtl/poly_engine.v \
    $root/rtl/keccak_round.v $root/rtl/keccak_sponge.v $root/rtl/hash_unit.v \
    $root/rtl/poly_io.v $root/rtl/kyber_core.v $root/rtl/kyber_axi.v \
    $root/rtl/kyber_zetas.vh $root/rtl/kyber_prog_rom.vh]
set_property include_dirs [list $root/rtl] [current_fileset]
set_property file_type {Verilog Header} [get_files *.vh]
update_compile_order -fileset sources_1

create_bd_design kyber_bd
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1"} $ps
set_property -dict [list CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} CONFIG.PCW_USE_M_AXI_GP0 {1}] $ps

set acc [create_bd_cell -type module -reference kyber_axi kyber_axi_0]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/ps7/M_AXI_GP0" Clk "Auto"} [get_bd_intf_pins kyber_axi_0/s_axi]
set seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] -filter {NAME =~ *kyber*}]
if {$seg ne ""} { set_property offset 0x43C00000 $seg; set_property range 16K $seg }
validate_bd_design
save_bd_design

make_wrapper -files [get_files kyber_bd.bd] -top
add_files -norecurse [file join $proj kyber_zed.gen sources_1 bd kyber_bd hdl kyber_bd_wrapper.v]
set_property top kyber_bd_wrapper [current_fileset]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
open_run impl_1
report_utilization    -file [file join $root vivado build zed_util.rpt]
report_timing_summary -file [file join $root vivado build zed_timing.rpt]
write_hw_platform -fixed -include_bit -force [file join $root vivado build kyber_zed.xsa]
puts "==== DONE: vivado/build/kyber_zed.xsa ===="

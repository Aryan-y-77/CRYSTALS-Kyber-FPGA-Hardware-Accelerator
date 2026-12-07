# Out-of-context synthesis + place & route of kyber_axi on the ZedBoard part.
# Gives utilization and timing for the accelerator alone (no PS, no board pins).
#   cd C:\CRYSTALS-Kyber-FPGA-Hardware-Accelerator
#   vivado -mode batch -source vivado\synth_ooc.tcl
# Reports land in vivado\build\ (util.rpt, timing.rpt, summary.txt).

set root  [file normalize [file join [file dirname [info script]] ..]]
set out   [file join $root vivado build]
set part  xc7z020clg484-1
set period 10.000 ;# 100 MHz; try 6.2 (161 MHz, paper) once this closes
file mkdir $out

set srcs [list \
    $root/Barret-Reduction/reduc.v $root/Butterfly.v \
    $root/rtl/basemul_unit.v $root/rtl/poly_ram.v $root/rtl/poly_engine.v \
    $root/rtl/keccak_round.v $root/rtl/keccak_sponge.v $root/rtl/hash_unit.v \
    $root/rtl/poly_io.v $root/rtl/kyber_core.v $root/rtl/kyber_axi.v]
read_verilog $srcs

set xdc [file join $out clk.xdc]
set fh [open $xdc w]
puts $fh "create_clock -period $period -name clk \[get_ports s_axi_aclk\]"
close $fh
read_xdc -mode out_of_context $xdc

synth_design -top kyber_axi -part $part -mode out_of_context -include_dirs [list $root/rtl]
opt_design
place_design
route_design

report_utilization    -file [file join $out util.rpt]
report_timing_summary -file [file join $out timing.rpt]
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set fh [open [file join $out summary.txt] w]
puts $fh "part      $part"
puts $fh "period_ns $period"
puts $fh "WNS_ns    $wns"
puts $fh "Fmax_MHz  [format %.1f [expr {1000.0 / ($period - $wns)}]]"
close $fh
puts "==== SUMMARY ===="
set fh [open [file join $out summary.txt] r]; puts [read $fh]; close $fh

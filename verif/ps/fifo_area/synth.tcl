set_param general.maxThreads 1
set top [lindex $argv 0]
set list_file [open [lindex $argv 1] r]
foreach file [split [string trim [read $list_file]] "\n"] {
    read_verilog -sv $file
}
close $list_file
synth_design -top $top -part xc7a200tfbg484-3 -flatten_hierarchy rebuilt \
    -generic {VLEN=16 BANKS=32 BUS_WIDTH=64 ENABLE_TRANSPOSE=1 p_cyclic_storage=1 p_precomputed_watermark=1}
create_clock -name clk -period 6.667 [get_ports clk]
report_utilization -file utilization.rpt
report_timing_summary -delay_type max -file timing_summary.rpt
report_timing -delay_type max -max_paths 20 -file timing_paths.rpt

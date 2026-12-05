if {$argc != 2} {
    error "usage: synth_multiplier_compare.tcl <top> <source>"
}
set top [lindex $argv 0]
set source [lindex $argv 1]
set_param general.maxThreads 1
read_verilog -sv $source
synth_design -top $top -part xc7a200tfbg484-3 -flatten_hierarchy rebuilt
create_clock -name clk -period 6.667 [get_ports clk]
report_utilization -file utilization.rpt
report_timing_summary -delay_type max -file timing_summary.rpt
report_timing -delay_type max -max_paths 20 -path_type full -file timing_paths.rpt
write_checkpoint -force synthesized.dcp

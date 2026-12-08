set variant [lindex $argv 0]
if {$variant ni {reference common}} {error "invalid variant"}
set_param general.maxThreads 2
read_verilog -sv accumulator_common.sv
set top [expr {$variant eq "reference" ? "accumulator_reference" : "accumulator_common"}]
synth_design -mode out_of_context -part xc7a200tfbg484-3 -top $top
create_clock -period 6.667 -name virtual_clock
set_input_delay 0 -clock virtual_clock [all_inputs]
set_output_delay 0 -clock virtual_clock [all_outputs]
set_max_delay 6.667 -from [all_inputs] -to [all_outputs]
report_utilization -file ${variant}_utilization.rpt
report_timing_summary -delay_type max -file ${variant}_timing.rpt
report_timing -delay_type max -max_paths 5 -file ${variant}_paths.rpt
exit

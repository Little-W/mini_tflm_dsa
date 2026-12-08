set variant [lindex $argv 0]
if {$variant ni {reference candidate}} {error "invalid variant"}
set_param general.maxThreads 1
read_verilog -sv parallel_prefix_native_differences.sv
if {$variant eq "reference"} {
  read_verilog -sv conv_coordinate_range.sv
  set top conv_coordinate_range
} else {
  read_verilog -sv conv_coordinate_range_candidate.sv
  set top conv_coordinate_range_candidate
}
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3
create_clock -name virtual_clock -period 6.667
set_input_delay 0 -clock virtual_clock [all_inputs]
set_output_delay 0 -clock virtual_clock [all_outputs]
set_max_delay 6.667 -from [all_inputs] -to [all_outputs]
report_utilization -file ${variant}_utilization.rpt
report_timing_summary -delay_type max -file ${variant}_timing.rpt
exit

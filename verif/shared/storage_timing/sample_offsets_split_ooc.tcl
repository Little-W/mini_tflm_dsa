set_param general.maxThreads 1
set variant [lindex $argv 0]
if {$variant eq "reference"} {
    set top conv_im2col_sample_offsets
    set source conv_im2col_sample_offsets.sv
} elseif {$variant eq "candidate"} {
    set top sample_offsets_split
    set source sample_offsets_split.sv
} else { error "Unknown variant" }
read_verilog -sv $source
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 -generic {p_lanes=8}
create_clock -period 6.667 -name virtual_clk
set_input_delay -clock virtual_clk 0.0 [all_inputs]
set_output_delay -clock virtual_clk 0.0 [all_outputs]
write_checkpoint -force ${variant}.dcp
report_timing_summary -file ${variant}_timing_summary.rpt
report_timing -delay_type max -max_paths 20 -file ${variant}_timing.rpt
report_utilization -file ${variant}_utilization.rpt

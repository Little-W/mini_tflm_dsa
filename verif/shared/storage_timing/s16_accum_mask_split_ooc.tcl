set_param general.maxThreads 1
set variant [lindex $argv 0]
if {$variant eq "reference"} {
    set top s16_dw_vector_accum_grouped
    set source s16_dw_vector_accum_grouped.sv
} elseif {$variant eq "candidate"} {
    set top s16_accum_mask_split
    set source s16_accum_mask_split.sv
} else { error "Unknown variant" }
read_verilog -sv $source
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3
create_clock -period 6.667 -name clk [get_ports clk]
report_timing_summary -file ${variant}_timing_summary.rpt
report_timing -delay_type max -max_paths 20 -file ${variant}_timing.rpt
report_utilization -file ${variant}_utilization.rpt

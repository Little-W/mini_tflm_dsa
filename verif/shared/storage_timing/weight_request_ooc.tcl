set_param general.maxThreads 1
set root [file normalize [lindex $argv 0]]
set out [file normalize [lindex $argv 1]]
set variant [lindex $argv 2]
if {$variant eq "reference"} {
    set top weight_request_reference
} elseif {$variant eq "candidate"} {
    set top weight_request_qualification
} else { error "Unknown variant" }
read_verilog -sv [file join $root verif shared storage_timing ${top}.sv]
synth_design -top $top -part xc7a200tfbg484-3 -mode out_of_context
create_clock -name virtual_clk -period 6.667
set_input_delay -clock virtual_clk 0.0 [all_inputs]
set_output_delay -clock virtual_clk 0.0 [all_outputs]
report_timing -delay_type max -max_paths 10 -file [file join $out ${variant}_timing.rpt]
report_utilization -file [file join $out ${variant}_utilization.rpt]

set_param general.maxThreads 1
set variant [lindex $argv 0]
if {$variant eq "reference"} {
    set top dma_context_rows_reference
} elseif {$variant eq "candidate"} {
    set top dma_context_rows_parallel
} else { error "Unknown variant" }
read_verilog -sv {add_equal_bit.sv add_equal_reduce.sv add_equal.sv dma_context_rows_parallel.sv}
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3
create_clock -period 6.667 -name clk [get_ports clk]
create_clock -period 6.667 -name capture_clk
set_input_delay -clock capture_clk 0.0 [get_ports {i_read_addr[*] i_current_row[*]}]
set_output_delay -clock capture_clk 0.0 [get_ports o_equal]
write_checkpoint -force ${variant}.dcp
report_timing_summary -file ${variant}_timing_summary.rpt
report_utilization -file ${variant}_utilization.rpt
set head [get_ports -quiet {i_read_addr[*]}]
set equal [get_ports -quiet o_equal]
if {[llength $head] != 2 || [llength $equal] != 1} { error "Expected comparison ports not found" }
set paths [get_timing_paths -quiet -delay_type max -from $head -to $equal -max_paths 1]
set out [open ${variant}_audit.txt w]
puts $out "head_inputs=[llength $head] output=[llength $equal] paths=[llength $paths]"
if {[llength $paths]} {
    puts $out "slack_ns=[get_property SLACK [lindex $paths 0]]"
    report_timing -delay_type max -from $head -to $equal -max_paths 10 -file ${variant}_head_to_equal.rpt
}
close $out

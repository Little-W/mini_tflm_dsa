set_param general.maxThreads 1
set variant [lindex $argv 0]
if {$variant eq "reference"} {
    set top axi_linear_block_dma
} elseif {$variant eq "candidate"} {
    set top axi_linear_block_dma_candidate
} else { error "Unknown variant" }
create_project -in_memory -part xc7a200tfbg484-3
set_property verilog_define {XILINX_FPGA=1 SYNTHESIS=1} [current_fileset]
read_verilog -sv {
    axi_linear_block_dma.sv axi_linear_block_dma_candidate.sv dma_context_rows_parallel.sv
    add_equal.sv add_equal_bit.sv add_equal_reduce.sv zero_reduce.sv regfile.v
}
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 -generic {
    DATA_WIDTH=16 SIZE=16 BUS_WIDTH=64 REG_WIDTH=32 CACHE_BLOCKS=4
    READ_OUTSTANDING=4 RD_CONTEXT_DEPTH=4 RD_TAG_WIDTH=3 WRITE_OUTSTANDING=4
}
create_clock -name clk -period 6.667 [get_ports clk]
create_clock -name virtual_clk -period 6.667
set_input_delay -clock virtual_clk 0 [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay -clock virtual_clk 0 [all_outputs]
write_checkpoint -force ${variant}.dcp
report_timing_summary -file ${variant}_timing_summary.rpt
report_utilization -file ${variant}_utilization.rpt
set head [get_pins -quiet -of_objects [get_cells -hier -quiet -filter {NAME =~ *rd_context_head_reg* && IS_SEQUENTIAL == 1}] -filter {REF_PIN_NAME == Q}]
set finish [get_ports -quiet rd_finish_beat]
if {[llength $head] == 0 || [llength $finish] != 1} { error "Expected head register or finish port not found" }
set paths [get_timing_paths -quiet -from $head -to $finish -delay_type max -max_paths 1]
set out [open ${variant}_audit.txt w]
puts $out "head_q_pins=[llength $head] finish_outputs=[llength $finish] paths=[llength $paths]"
if {[llength $paths]} {
    puts $out "slack_ns=[get_property SLACK [lindex $paths 0]]"
    report_timing -from $head -to $finish -delay_type max -max_paths 10 -file ${variant}_head_to_finish.rpt
}
close $out

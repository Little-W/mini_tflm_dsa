if {$argc != 1} { error "usage: synth_factor_isolated.tcl <rtl-root>" }
set root [file normalize [lindex $argv 0]]
set_param general.maxThreads 1
read_verilog -sv [file join $root npu/writeback/requant_pkg.sv]
read_verilog -sv [glob [file join $root common/arithmetic/*.sv]]
read_verilog -sv [glob [file join $root common/compare/*.sv]]
read_verilog -sv [file join $root common/memory/regfile.v]
read_verilog -sv [glob [file join $root npu/writeback/requant/*.sv]]
synth_design -top vec_requant -part xc7a200tfbg484-3 -flatten_hierarchy rebuilt \
    -generic {VLEN=16 p_compute_lanes=2 MAX_IA_REUSE=1 p_input_rows=16}
create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock clk [all_outputs]
report_utilization -file utilization.rpt
report_timing_summary -delay_type max -file timing_summary.rpt
report_timing -delay_type max -max_paths 50 -file timing_paths.rpt
set factor_pins [get_pins -hier -quiet -filter {NAME =~ *factor_q_reg*/D || NAME =~ *factor_q_reg*/S || NAME =~ *factor_q_reg*/R}]
if {[llength $factor_pins] == 0} { error "factor register pins not found" }
report_timing -delay_type max -to $factor_pins -max_paths 50 -file factor_paths.rpt
write_checkpoint -force synthesized.dcp

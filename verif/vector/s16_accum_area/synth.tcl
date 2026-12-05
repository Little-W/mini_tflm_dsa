set root [file normalize [lindex $argv 0]]
set variant [lindex $argv 1]
set out [file normalize "$root/build/verification/s16_accum_area/$variant"]
file mkdir $out
set_param general.maxThreads 1
create_project -in_memory -part xc7a200tfbg484-3
if {$variant eq "reference" || $variant eq "current32"} {
  read_verilog -sv "$root/rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv"
  set top s16_dw_vector_accum_grouped
} elseif {$variant eq "candidate"} {
  read_verilog -sv "$root/verif/vector/s16_accum_area/s16_dw_vector_accum_candidate.sv"
  set top s16_dw_vector_accum_candidate
} elseif {$variant eq "fast_overflow"} {
  read_verilog -sv "$root/verif/vector/s16_accum_area/s16_dw_vector_accum_fast_overflow.sv"
  set top s16_dw_vector_accum_fast_overflow
} elseif {$variant eq "operand"} {
  read_verilog -sv "$root/verif/vector/s16_accum_area/s16_dw_vector_accum_operand.sv"
  set top s16_dw_vector_accum_operand
} elseif {$variant eq "dual"} {
  read_verilog -sv "$root/verif/vector/s16_accum_area/s16_dw_vector_accum_dual.sv"
  set top s16_dw_vector_accum_dual
} elseif {$variant eq "parallel_overflow"} {
  read_verilog -sv "$root/verif/vector/s16_accum_area/s16_dw_vector_accum_parallel_overflow.sv"
  set top s16_dw_vector_accum_parallel_overflow
} else {
  error "Unknown variant: $variant"
}
synth_design -top $top -part xc7a200tfbg484-3 -mode out_of_context
create_clock -period 10.000 -name clk [get_ports clk]
set_output_delay 0 -clock clk [get_ports o_snapshot_overflow]
report_utilization -file "$out/${variant}_utilization.rpt"
report_timing_summary -file "$out/${variant}_timing.rpt"
report_timing -delay_type max -max_paths 10 -file "$out/${variant}_paths.rpt"
report_timing -delay_type max -max_paths 10 -to [get_ports o_snapshot_overflow] -file "$out/${variant}_overflow_paths.rpt"
report_timing -delay_type max -max_paths 10 -from [get_cells -hier *pending_group_reg*] -to [get_ports o_snapshot_overflow] -file "$out/${variant}_group_overflow_paths.rpt"
write_verilog -force -mode funcsim "$out/${variant}_netlist.v"

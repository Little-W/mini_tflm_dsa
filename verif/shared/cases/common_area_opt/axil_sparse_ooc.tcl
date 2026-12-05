set root [file normalize [file join [file dirname [info script]] ../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
set_param general.maxThreads 2
foreach mode {0 1} {
  read_verilog -sv $root/test/common_area_opt/axil_read_select.sv
  read_verilog -sv $root/test/common_area_opt/axil_sparse_select.sv
  synth_design -mode out_of_context -top axil_sparse_select -part xc7a200tfbg484-3 -generic p_decoded=$mode
  set_max_delay 6.667 -from [all_inputs] -to [all_outputs]
  report_utilization -file $out/mode${mode}_util.rpt
  report_timing -delay_type max -max_paths 1 -file $out/mode${mode}_timing.rpt
  close_design
  remove_files [get_files -quiet *]
}

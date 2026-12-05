set root [file normalize [file join [file dirname [info script]] ../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
foreach variant {reference candidate} {
  read_verilog -sv $root/test/common_area_opt/vector_rotation.sv
  synth_design -mode out_of_context -top vector_rotation_${variant} -part xc7a200tfbg484-3 -generic p_width=16
  set_max_delay 6.667 -from [all_inputs] -to [all_outputs]
  report_utilization -file $out/${variant}_util.rpt
  report_timing -delay_type max -max_paths 1 -file $out/${variant}_timing.rpt
  close_design
  remove_files [get_files -quiet *]
}

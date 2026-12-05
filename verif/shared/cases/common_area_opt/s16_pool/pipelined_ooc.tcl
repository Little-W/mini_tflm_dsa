set root [file normalize [file join [file dirname [info script]] ../../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
set_param general.maxThreads 2
foreach taps {256 65535} {
  read_verilog -sv $root/test/common_area_opt/s16_pool/s16_avg_pool_pipelined.sv
  synth_design -mode out_of_context -top s16_avg_pool_pipelined -part xc7a200tfbg484-3 -generic p_max_taps=$taps
  create_clock -name clk -period 6.667 [get_ports clk]
  set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
  set_output_delay 0 -clock clk [all_outputs]
  report_utilization -file $out/taps${taps}_util.rpt
  report_timing_summary -delay_type max -file $out/taps${taps}_timing.rpt
  report_timing -delay_type max -max_paths 5 -file $out/taps${taps}_paths.rpt
  close_design
  remove_files [get_files -quiet *]
}

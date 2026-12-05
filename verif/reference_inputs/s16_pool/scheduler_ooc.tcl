set root [file normalize [file join [file dirname [info script]] ../../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
set_param general.maxThreads 2
foreach units {1 4 8} {
  read_verilog -sv [list \
    $root/test/common_area_opt/s16_pool/s16_avg_pool_divider.sv \
    $root/test/common_area_opt/s16_pool/s16_avg_pool_pipelined.sv \
    $root/test/common_area_opt/s16_pool/s16_avg_pool_parallel.sv \
    $root/test/common_area_opt/s16_pool/s16_pool16_scheduler.sv]
  synth_design -mode out_of_context -top s16_pool16_scheduler -part xc7a200tfbg484-3 \
    -generic "p_lanes=16 p_tag_width=8 p_max_taps=256 p_dividers=$units"
  create_clock -name clk -period 6.667 [get_ports clk]
  set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
  set_output_delay 0 -clock clk [all_outputs]
  report_utilization -file $out/units${units}_util.rpt
  report_timing_summary -delay_type max -file $out/units${units}_timing.rpt
  report_timing -delay_type max -max_paths 5 -file $out/units${units}_paths.rpt
  close_design
  remove_files [get_files -quiet *]
}

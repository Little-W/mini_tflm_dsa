set root [file normalize [file join [file dirname [info script]] ../..]]
set snapshots $root/build/common_area_opt_runtime_frontend
set out [file normalize [lindex $argv 0]]
file mkdir $out
set_param general.maxThreads 2
foreach variant {reference candidate} {
  set base $snapshots/$variant
  set_property include_dirs [list $base/include] [current_fileset]
  read_verilog -sv [list \
    $base/rtl/npu/conv/im2col/conv_im2col_pkg.sv \
    $base/rtl/npu/conv/im2col/conv_im2col_frontend_pkg.sv \
    $base/rtl/npu/conv/im2col/shared/conv_descriptor_match.sv \
    $base/rtl/npu/conv/im2col/control/conv_runtime_wrap_difference.sv \
    $base/rtl/npu/conv/im2col/control/conv_runtime_coordinate_select.sv \
    $base/rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv]
  if {$variant eq "candidate"} {
    read_verilog -sv $base/rtl/npu/conv/im2col/control/runtime_decode_candidate.sv
  }
  synth_design -mode out_of_context -top conv_im2col_runtime_registers -part xc7a200tfbg484-3 -verilog_define {SYNTHESIS XILINX_FPGA} \
    -generic {p_size=16 p_slot_width=3 p_count_width=5 p_chunk_width=4 p_coord_width=35 p_read_width=64 p_word_shift=3 p_row_high_width=27 p_cache_sets=16 p_cache_ways=2 p_saved_group_lanes=8 p_register_descriptor=1}
  create_clock -name clk -period 6.667 [get_ports clk]
  set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
  set_output_delay 0 -clock clk [all_outputs]
  report_utilization -file $out/${variant}_util.rpt
  report_timing_summary -delay_type max -file $out/${variant}_timing.rpt
  close_design
  remove_files [get_files -quiet *]
}

set variant [lindex $argv 0]
set root [file normalize ../../..]
if {$variant ni {reference candidate}} {error "invalid variant"}
set_param general.maxThreads 2
set_property verilog_define {XILINX_FPGA GEMPACT_PS_COMPRESS GEMMORA_PS_FORCE_RAW} [current_fileset]
foreach source {
  rtl/npu/conv/im2col/conv_im2col_pkg.sv
  rtl/npu/vector/vector_engine_pkg.sv
  rtl/npu/vector/vector_engine_control_pkg.sv
  rtl/common/arithmetic/parallel_prefix_native_differences.sv
  rtl/common/logic/zero_reduce.sv
  rtl/common/compare/unsigned_compare.sv
  rtl/common/logic/onehot_mux_group.sv
  rtl/common/logic/onehot_mux.sv
  rtl/npu/conv/vector/control/vector_engine_error_select.sv
  rtl/npu/conv/vector/control/vector_tap_update_select.sv
} {read_verilog -sv $root/$source}
if {$variant eq "reference"} {
  read_verilog -sv $root/rtl/npu/conv/vector/control/vector_engine_control.sv
  set top vector_engine_control
} else {
  read_verilog -sv $root/build/verification/vector_control_area/vector_engine_control_candidate.sv
  set top vector_engine_control_candidate
}
read_xdc $root/verif/shared/vector_control_area/ooc.xdc
synth_design -mode out_of_context -part xc7a200tfbg484-3 -top $top -generic {p_tile=16 p_bus_width=64 p_dma_size=64 p_pe_count=8 p_window_lanes=8 p_shared_storage_enable=1 p_shared_storage_addr_width=12 p_max_taps=49 p_pool_max_taps=256}
report_utilization -file $variant/utilization.rpt
report_timing_summary -delay_type max -max_paths 5 -file $variant/timing.rpt
report_timing -delay_type max -max_paths 5 -file $variant/paths.rpt
exit

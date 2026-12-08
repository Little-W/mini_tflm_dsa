set_param general.maxThreads 1
set root [file normalize [lindex $argv 0]]
set sources_file [file normalize [lindex $argv 1]]
set top [lindex $argv 2]
if {$top ni {npu_task_configuration npu_task_configuration_candidate}} {
    error "Unsupported top module: $top"
}
create_project -in_memory -part xc7a200tfbg484-3
set_property include_dirs [list [file join $root include]] [current_fileset]
set_property verilog_define {SYNTHESIS=1 XILINX_FPGA=1 XILINX_CLK_WIZ_IP=1 GEMPACT_PS_COMPRESS=1 GEMMORA_PS_POOL_BYTES=49152 GEMMORA_PS_FORCE_RAW=1} [current_fileset]
set channel [open $sources_file r]
set sources [split [string trim [read $channel]] "\n"]
close $channel
foreach source $sources {read_verilog -sv $source}
set generics {
    p_bus_width=64 p_data_width=16 p_dim_count_width=29
    p_enable_is_mode=1 p_enable_per_channel=1 p_frame_exec_enabled=1
    p_ia_cache_blocks=4 p_ia_compact_enable=0 p_ia_data_width=16
    p_ia_reuse_num_max=16 p_ia_reuse_w=5 p_is_bias_valid_w=9
    p_kernel_data_width=16 p_oa_fifo_banks=32 p_oa_s16_fifo_banks=4
    p_ps_frame_count_width=5 p_ps_required_width=14 p_ps_row_count_width=9
    p_ps_storage_rows=799 p_reg_width=32 p_shared_bank_bytes=8192
    p_shared_physical_banks=7 p_shared_physical_banks_width=3
    p_shared_ps_directory_rows=1024 p_shared_ram_enabled=1 p_shared_total_bytes=57344
    p_size=16 p_size_shift=4 p_vector_shared_ia_banks=1 p_w_reuse_num_max=16 p_w_reuse_w=5
}
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 \
    -flatten_hierarchy rebuilt -generic $generics
create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock clk [all_outputs]
report_utilization -file utilization.rpt
report_utilization -hierarchical -file utilization_hier.rpt
report_timing_summary -delay_type max -file timing_summary.rpt
report_timing -delay_type max -max_paths 20 -file timing_paths.rpt

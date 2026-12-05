set_param general.maxThreads 1
set output_dir [lindex $argv 0]
set source_file [lindex $argv 1]
read_verilog -sv $source_file
synth_design -mode out_of_context -top window_response_fifo2 -part xc7a200tfbg484-3 -generic {p_width=144}
create_clock -name clk -period 6.667 [get_ports i_clk]
report_utilization -file [file join $output_dir utilization.rpt]
report_timing_summary -file [file join $output_dir timing_summary.rpt]
report_timing -delay_type max -max_paths 20 -file [file join $output_dir timing_paths.rpt]
write_checkpoint -force [file join $output_dir fifo_synth.dcp]

set_param general.maxThreads 1
set output_dir [lindex $argv 0]
set buffered [lindex $argv 1]
set sources [lrange $argv 2 end]
foreach source $sources { read_verilog -sv $source }
synth_design -mode out_of_context -top window_queue_fifo_ooc -part xc7a200tfbg484-3 -generic "p_buffered=$buffered"
create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk && NAME != rst_n}]
set_output_delay 0 -clock clk [all_outputs]
set_false_path -from [get_ports rst_n]
report_utilization -file [file join $output_dir utilization.rpt]
report_timing_summary -file [file join $output_dir timing_summary.rpt]
report_timing -delay_type max -max_paths 10 -from [get_ports frontend_error] -to [get_ports frontend_valid] -file [file join $output_dir error_to_descriptor.rpt]
report_timing -delay_type max -max_paths 10 -from [get_ports input_ready*] -to [get_ports frontend_valid] -file [file join $output_dir consumer_to_descriptor.rpt]
write_checkpoint -force [file join $output_dir synth.dcp]

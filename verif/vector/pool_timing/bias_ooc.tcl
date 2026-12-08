set source_file [file normalize $::env(BIAS_SOURCE)]
set top_module $::env(BIAS_TOP)
set_param general.maxThreads 1
read_verilog -sv $source_file
synth_design -top $top_module -part xc7a200tfbg484-3 -mode out_of_context \
    -generic {p_channels=16 p_bus_width=64}

create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock clk [get_ports -filter {DIRECTION == OUT}]

report_utilization -file utilization.rpt
report_timing_summary -delay_type max -report_unconstrained -file timing_summary.rpt
report_timing -delay_type max -max_paths 20 -nworst 1 -file worst_paths.rpt
report_timing -delay_type max -to [get_ports o_ready] -max_paths 20 -nworst 1 \
    -file ready_paths.rpt
exit

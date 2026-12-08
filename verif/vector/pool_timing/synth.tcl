set src $::env(POOL_SOURCE)
read_verilog -sv $src
synth_design -top s16_window_coverage -part xc7a200tfbg484-3 -mode out_of_context
create_clock -period 6.667 [get_ports clk]
set_input_delay 0 -clock [get_clocks] [get_ports i_request_fire]
report_timing -from [get_ports i_request_fire] -max_paths 10 -file request_timing.rpt
report_utilization -file utilization.rpt
exit

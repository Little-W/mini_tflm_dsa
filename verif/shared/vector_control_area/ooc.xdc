create_clock -name core_clk -period 6.667 [get_ports clk]
create_clock -name interface_clk -period 6.667
set_input_delay 0 -clock interface_clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock interface_clk [get_ports -filter {DIRECTION == OUT}]

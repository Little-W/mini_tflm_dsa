create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports {i_*}]
set_output_delay 0 -clock clk [get_ports {o_*}]

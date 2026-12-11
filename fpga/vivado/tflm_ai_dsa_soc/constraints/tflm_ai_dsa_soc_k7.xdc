# XC7K325T board clock and I/O assignments.
set_property PACKAGE_PIN AG10 [get_ports sys_clk_p]
set_property PACKAGE_PIN AH10 [get_ports sys_clk_n]
set_property IOSTANDARD DIFF_SSTL15 [get_ports {sys_clk_p sys_clk_n}]
create_clock -period 5.000 -name sys_clk_p [get_ports sys_clk_p]
set_input_jitter [get_clocks sys_clk_p] 0.050

# UART.
set_property PACKAGE_PIN H12 [get_ports UART_0_rxd]
set_property PACKAGE_PIN J12 [get_ports UART_0_txd]
set_property IOSTANDARD LVCMOS33 [get_ports {UART_0_rxd UART_0_txd}]

# User LEDs.
set_property PACKAGE_PIN B12 [get_ports {user_led_tri_o[0]}]
set_property PACKAGE_PIN A12 [get_ports {user_led_tri_o[1]}]
set_property PACKAGE_PIN D13 [get_ports {user_led_tri_o[2]}]
set_property PACKAGE_PIN B13 [get_ports {user_led_tri_o[3]}]
set_property IOSTANDARD LVCMOS33 [get_ports {user_led_tri_o[*]}]

# The startup reset is released by the Clock Wizard lock synchronizer.
set_false_path -quiet -from [get_pins -hierarchical -quiet *soc_rst_n_sync_reg*/Q]

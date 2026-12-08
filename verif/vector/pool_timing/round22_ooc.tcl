# Set POOL_SOURCE to the RTL file for the selected comparison run.
set_param general.maxThreads 1
set source_file [file normalize $::env(POOL_SOURCE)]
read_verilog -sv $source_file
synth_design -top s16_window_coverage -part xc7a200tfbg484-3 -mode out_of_context

create_clock -name clk -period 6.667 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock clk [get_ports -filter {DIRECTION == OUT}]

report_utilization -file utilization.rpt
report_timing_summary -delay_type max -report_unconstrained -file timing_summary.rpt

# A response may influence either the data or enable pin of the output register.
set done_reg [get_cells -hier -filter {NAME =~ *o_done_error_reg}]
if {[llength $done_reg] != 1} {
  error "Expected exactly one o_done_error register, found [llength $done_reg]"
}
set done_pins [get_pins -of_objects $done_reg -filter {REF_PIN_NAME == D || REF_PIN_NAME == CE}]
if {[llength $done_pins] == 0} {
  error "No data or enable pin found on o_done_error register"
}
foreach {label pattern} {
  active {i_active*}
  request {i_request_fire}
  response {i_response_fire}
} {
  set source_ports [get_ports -filter "NAME =~ $pattern"]
  if {[llength $source_ports] == 0} {
    error "No input ports found for $label"
  }
  report_timing -delay_type max -from $source_ports -to $done_pins \
      -max_paths 10 -nworst 1 -file "${label}_to_done_error.rpt"
}
exit

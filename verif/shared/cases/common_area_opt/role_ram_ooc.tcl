set root [file normalize [file join [file dirname [info script]] ../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
set_param general.maxThreads 2
foreach variant {reference candidate} {
  if {$variant eq "reference"} {
    set source_file $root/rtl/npu/buffers/shared/ia_ps_role_ram.sv
    set top ia_ps_role_ram
  } else {
    set source_file $root/test/common_area_opt/role_ram_byte_candidate.sv
    set top role_ram_byte_candidate
  }
  read_verilog -sv $source_file
  synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 -generic {p_depth=128 p_addr_width=7}
  create_clock -name clk -period 6.667 [get_ports clk]
  set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
  set_output_delay 0 -clock clk [all_outputs]
  report_utilization -file $out/${variant}_util.rpt
  report_timing_summary -delay_type max -file $out/${variant}_timing.rpt
  close_design
  remove_files [get_files -quiet *]
}

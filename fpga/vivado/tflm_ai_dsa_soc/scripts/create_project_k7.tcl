# Create an openable Kintex-7 project with startup reset from Clock Wizard lock.
# Usage:
#   vivado -mode batch -source fpga/vivado/tflm_ai_dsa_soc/scripts/create_project_k7.tcl
#   vivado -mode batch -source fpga/vivado/tflm_ai_dsa_soc/scripts/create_project_k7.tcl \
#       -tclargs build/vivado/tflm_ai_dsa_soc_k7 xc7k325tffg900-2 16 4

set script_dir [file dirname [file normalize [info script]]]
set export_dir [file normalize [file join $script_dir ..]]
set default_project_dir [file normalize [file join $script_dir .. .. .. .. build vivado tflm_ai_dsa_soc_k7]]
set project_dir $default_project_dir
set part_name xc7k325tffg900-2
set board_clk_mhz_value 200.000
set board_clk_source_value Differential_clock_capable_pin
set board_clk_jitter_ps_value 50.000
if {[llength $argv] >= 1} { set project_dir [file normalize [lindex $argv 0]] }
if {[llength $argv] >= 2} { set part_name [lindex $argv 1] }
if {$part_name ne "xc7k325tffg900-2"} {
    error "XC7K325T project requires part xc7k325tffg900-2, got '$part_name'"
}

set forwarded_args [list $project_dir $part_name]
if {[llength $argv] > 2} {
    lappend forwarded_args {*}[lrange $argv 2 end]
}
set argv $forwarded_args
source [file join $script_dir create_project.tcl]

set clk_wiz_ip [get_ips clk_wiz_0]
if {[get_property CONFIG.PRIM_SOURCE $clk_wiz_ip] ne $board_clk_source_value} {
    error "Clock Wizard source is not configured for a differential clock input"
}
if {[get_property CONFIG.PRIM_IN_FREQ $clk_wiz_ip] != $board_clk_mhz_value} {
    error "Clock Wizard input frequency is not configured for 200 MHz"
}

set wrapper_file [file join $export_dir rtl fpga_top_k7.sv]
add_files -norecurse -fileset sources_1 $wrapper_file
set_property top fpga_top_k7 [get_filesets sources_1]
update_compile_order -fileset sources_1

set old_xdc [get_files -quiet -all [file join $export_dir constraints tflm_ai_dsa_soc.xdc]]
if {[llength $old_xdc] > 0} {
    remove_files $old_xdc
}
add_files -norecurse -fileset constrs_1 \
    [file join $export_dir constraints tflm_ai_dsa_soc_k7.xdc]

puts "K7 top: fpga_top_k7"
puts "K7 part: $part_name"
puts "K7 clock pins: AG10/AH10, 200 MHz differential input, $core_clk_mhz_value MHz SoC clock"
puts "K7 constraints: [file join $export_dir constraints tflm_ai_dsa_soc_k7.xdc]"

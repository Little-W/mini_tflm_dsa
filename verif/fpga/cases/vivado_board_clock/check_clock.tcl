set project [file normalize [lindex $argv 0]]
set directory [file normalize [lindex $argv 1]]
open_project $project
open_run synth_1
source [file normalize scripts/fpga/vivado_soc_reports.tcl]
soc_reports::write_core_clock $directory fpga_top
exit

# 对已综合的板级工程执行布局布线并保存完整时序检查。
set project [file normalize [lindex $argv 0]]
set directory [file normalize [lindex $argv 1]]
file mkdir $directory
open_project $project
source [file normalize scripts/fpga/vivado_soc_reports.tcl]
open_run synth_1
soc_reports::write_core_clock $directory fpga_top
soc_reports::check_array $directory 16
close_design
launch_runs impl_1 -to_step route_design -jobs 2
wait_on_run impl_1
if {![string match "*Complete*" [get_property STATUS [get_runs impl_1]]]} {
    error "Implementation did not complete successfully"
}
open_run impl_1
soc_reports::write $directory fpga_top
write_checkpoint -force [file join $directory fpga_top_routed.dcp]
report_route_status -file [file join $directory fpga_top_route_status.rpt]
timing_checks::check_implementation $directory
soc_reports::check_array $directory 16
exit

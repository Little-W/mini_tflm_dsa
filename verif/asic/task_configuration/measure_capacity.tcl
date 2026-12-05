set variant [lindex $argv 0]
set output_dir [lindex $argv 1]
set root [file normalize [file join [file dirname [info script]] ../../..]]
if {$variant ni {reference shared}} {error "invalid variant"}
file mkdir $output_dir
set_param general.maxThreads 2
read_verilog -sv $root/rtl/npu/control/ps_capacity_limits.sv
read_verilog -sv $root/verif/asic/task_configuration/ps_capacity_limits_shared.sv
if {$variant eq "shared"} {
    set_property verilog_define SHARED_CAPACITY [current_fileset]
    read_verilog -sv $root/verif/asic/task_configuration/capacity_measure_top.sv
} else {
    read_verilog -sv $root/verif/asic/task_configuration/capacity_measure_top.sv
}
read_xdc $root/verif/asic/task_configuration/measure_capacity.xdc
synth_design -top capacity_measure_top -part xc7a200tfbg484-3
report_utilization -file $output_dir/utilization.rpt
report_timing_summary -delay_type max -max_paths 10 -file $output_dir/timing_summary.rpt
report_timing -delay_type max -max_paths 5 -path_type full -file $output_dir/timing_paths.rpt
exit

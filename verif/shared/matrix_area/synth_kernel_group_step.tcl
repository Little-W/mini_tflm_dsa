set_param general.maxThreads 1
set root [file normalize [file join [file dirname [info script]] ../../..]]
set top [lindex $argv 0]
if {$top ni {kernel_group_step kernel_group_step_candidate}} {
    error "Expected kernel_group_step or kernel_group_step_candidate"
}
read_verilog -sv [file join $root rtl/npu/loaders/kernel/kernel_group_step.sv]
read_verilog -sv [file join $root verif/shared/matrix_area/kernel_group_step_candidate.sv]
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 \
    -generic {p_width=32 p_count_width=29} -flatten_hierarchy rebuilt
create_clock -name virtual_clock -period 6.667
set_input_delay 0 -clock virtual_clock [all_inputs]
set_output_delay 0 -clock virtual_clock [all_outputs]
report_utilization -file utilization.rpt
report_timing -delay_type max -max_paths 20 -file timing.rpt

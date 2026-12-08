set_param general.maxThreads 1
set variant_dir [file normalize [lindex $argv 0]]
set kind [lindex $argv 1]
if {$kind ni {reference candidate}} {error "Expected reference or candidate"}
foreach keep {0 1} {
    foreach use_dsp {0 1} {
        set top ${kind}_k${keep}_d${use_dsp}
        read_verilog -sv $variant_dir/${top}.sv
        file mkdir $variant_dir/results/$top
        synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3 \
            -generic {p_width=32 p_count_width=29} -flatten_hierarchy rebuilt
        create_clock -name virtual_clock -period 6.667
        set_input_delay 0 -clock virtual_clock [all_inputs]
        set_output_delay 0 -clock virtual_clock [all_outputs]
        report_utilization -file $variant_dir/results/$top/utilization.rpt
        report_timing_summary -delay_type max -file $variant_dir/results/$top/timing_summary.rpt
        report_timing -delay_type max -max_paths 20 -file $variant_dir/results/$top/timing.rpt
        close_design
    }
}

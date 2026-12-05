set root [file normalize [file join [file dirname [info script]] ../..]]
set_param general.maxThreads 2
open_checkpoint $root/build/vivado_soc_area_timing_round1_20261129/soc_top_synth.dcp
set out [open $root/build/common_area_opt_arithmetic/instance_widths.txt w]
set cells [get_cells -hierarchical -filter {REF_NAME =~ parallel_prefix_native_sums* || REF_NAME =~ parallel_prefix_native_differences*}]
foreach cell $cells {
    set low 0
    set high 0
    foreach pin [get_pins -of_objects $cell] {
        set name [get_property REF_PIN_NAME $pin]
        if {[regexp {^i_low_a(\[[0-9]+\])?$} $name]} {incr low}
        if {[regexp {^i_high_a(\[[0-9]+\])?$} $name]} {incr high}
    }
    puts $out "$cell $low $high"
}
close $out
close_design

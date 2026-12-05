set root [file normalize [file join [file dirname [info script]] ../..]]
set_param general.maxThreads 1
open_checkpoint -ignore_timing $root/build/vivado_soc_area_timing_round7_retry1_20261203/soc_top_synth.dcp
set instance u_npu_axil_top/u_npu_top/g_vector_engine.u_engine/u_control
set counts [dict create]
set paths [open $root/build/common_area_opt_arithmetic/vector_control_round7_lut_paths.txt w]
foreach cell [get_cells -hierarchical -filter {REF_NAME =~ LUT*}] {
    if {[string first "${instance}/" $cell] != 0} { continue }
    puts $paths $cell
    set leaf [lindex [split $cell /] end]
    regsub {_i_[0-9]+$} $leaf {} group
    regsub {\[[0-9]+\]$} $group {} group
    dict incr counts $group
}
close $paths
set rows {}
dict for {name count} $counts { lappend rows [list $count $name] }
set out [open $root/build/common_area_opt_arithmetic/vector_control_round7_luts.txt w]
foreach row [lsort -integer -decreasing -index 0 $rows] { puts $out $row }
close $out
close_design

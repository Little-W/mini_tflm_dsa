set root [file normalize [file join [file dirname [info script]] ../..]]
set out [file normalize [lindex $argv 0]]
file mkdir $out
set variants [lrange $argv 1 end]
if {[llength $variants] == 0} { set variants {original candidate packed} }
foreach operation {sums differences} {
    foreach variant $variants {
        if {$variant eq "original"} {
            set source_file $root/rtl/common/arithmetic/parallel_prefix_native_${operation}.sv
            set top parallel_prefix_native_${operation}
        } elseif {$variant eq "candidate"} {
            set source_file $root/test/common_area_opt/candidate_${operation}.sv
            set top candidate_${operation}
        } elseif {$variant eq "packed"} {
            set source_file $root/test/common_area_opt/packed_${operation}.sv
            set top packed_${operation}
        } else {
            set source_file $root/test/common_area_opt/guarded_${operation}.sv
            set top guarded_${operation}
        }
        read_verilog -sv $source_file
        synth_design -top $top -part xc7a200tfbg484-3 -mode out_of_context
        set_max_delay 6.667 -from [all_inputs] -to [all_outputs]
        report_utilization -file $out/${operation}_${variant}_util.rpt
        report_timing -delay_type max -max_paths 1 -file $out/${operation}_${variant}_timing.rpt
        if {$variant eq "guarded" || $variant eq "original"} {
            write_verilog -force -mode funcsim $out/${operation}_${variant}_netlist.v
        }
        close_design
        remove_files [get_files -quiet *]
    }
}

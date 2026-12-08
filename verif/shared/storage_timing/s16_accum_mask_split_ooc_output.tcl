set_param general.maxThreads 1
set variant [lindex $argv 0]
if {$variant eq "reference"} {
    set top s16_dw_vector_accum_grouped
    set source s16_dw_vector_accum_grouped.sv
} elseif {$variant eq "candidate"} {
    set top s16_accum_mask_split
    set source s16_accum_mask_split.sv
} else { error "Unknown variant" }
read_verilog -sv $source
synth_design -mode out_of_context -top $top -part xc7a200tfbg484-3
set clock_port [get_ports -quiet clk]
set overflow_port [get_ports -quiet o_snapshot_overflow]
if {[llength $clock_port] != 1 || [llength $overflow_port] != 1} {
    error "Required clock or overflow output is missing"
}
create_clock -period 6.667 -name clk $clock_port
create_clock -period 6.667 -name capture_clk
set_output_delay -clock capture_clk 0.0 $overflow_port
write_checkpoint -force ${variant}.dcp
report_exceptions -file ${variant}_exceptions.rpt
report_timing_summary -file ${variant}_timing_summary.rpt
report_utilization -file ${variant}_utilization.rpt
set audit [open ${variant}_mask_audit.txt w]
puts $audit "clock_port=$clock_port overflow_port=$overflow_port capture_clock=capture_clk output_delay_ns=0.0 period_ns=6.667"
foreach mask_name {pending_mask overflow_mask} {
    set cells [get_cells -hier -quiet -filter "NAME =~ *${mask_name}_reg* && IS_SEQUENTIAL == 1"]
    set pins [get_pins -quiet -of_objects $cells -filter {REF_PIN_NAME == Q}]
    puts $audit "${mask_name}_cells=[llength $cells] ${mask_name}_q_pins=[llength $pins]"
    foreach pin $pins {
        set sinks [all_fanout -flat -endpoints_only -from $pin]
        puts $audit "pin=$pin endpoint_fanout=[llength $sinks]"
    }
    if {[llength $pins] > 0} {
        set paths [get_timing_paths -quiet -delay_type max -from $pins -to $overflow_port -max_paths 1]
        puts $audit "${mask_name}_to_overflow_paths=[llength $paths]"
        if {[llength $paths] > 0} {
            puts $audit "${mask_name}_slack_ns=[get_property SLACK [lindex $paths 0]]"
            report_timing -delay_type max -from $pins -to $overflow_port -max_paths 20 -file ${variant}_${mask_name}_to_overflow.rpt
        }
    }
}
close $audit

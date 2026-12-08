# Run after opening an already synthesized SoC checkpoint.
set destination [file normalize [lindex $argv 0]]
file mkdir $destination
set_param general.maxThreads 1
set max_endpoints 1000000
set failed_paths [get_timing_paths -quiet -delay_type max -slack_lesser_than 0 \
    -max_paths $max_endpoints -nworst 1]
set failed_count [llength $failed_paths]
if {$failed_count >= $max_endpoints} {error "failed endpoint limit reached"}
set report [open [file join $destination failed_endpoint_count.txt] w]
puts $report "failed_paths $failed_count"
close $report
report_timing -delay_type max -max_paths 500 -nworst 1 -path_type full \
    -file [file join $destination top_500_endpoint_paths.rpt]
if {$failed_count > 0} {
    report_timing -delay_type max -slack_lesser_than 0 -max_paths $max_endpoints \
        -nworst 1 -path_type full -file [file join $destination all_failed_endpoint_paths.rpt]
} else {
    set report [open [file join $destination all_failed_endpoint_paths.rpt] w]
    puts $report "No setup-failing endpoints."
    close $report
}

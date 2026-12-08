# Run separately for each immutable source snapshot with the same Vivado build.
if {[llength $argv] != 2} {error "expected source snapshot and new output directory"}
set snapshot [file normalize [lindex $argv 0]]
set output [file normalize [lindex $argv 1]]
if {[file exists $output]} {error "output directory already exists"}
if {[version -short] ne "2024.2"} {error "Vivado 2024.2 is required"}
set ::env(VIVADO_JOBS) 1
set argv [list $output]
source [file join $snapshot scripts fpga vivado_synth_soc.tcl]
set argv [list [file join $output endpoint_reports]]
source [file join [file dirname [file normalize [info script]]] report_endpoints.tcl]

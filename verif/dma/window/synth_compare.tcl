set_param general.maxThreads 1
set source [lindex $argv 0]
set report [lindex $argv 1]
read_verilog -sv $source
synth_design -top s16_window_coalesce -part xc7a200tfbg484-3 -flatten_hierarchy rebuilt
report_utilization -file $report
puts "COALESCE_SYNTH_COMPLETE"

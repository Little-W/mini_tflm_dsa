set style [lindex $argv 0]
set out [file normalize [lindex $argv 1]]
file mkdir $out
read_verilog -sv rtl/soc/memory/axi_inferred_shared_ram_bank.sv
synth_design -top axi_inferred_shared_ram_bank -part xcvu3p-ffvc1517-2-i -mode out_of_context -generic RAM_STYLE=$style
report_utilization -file [file join $out utilization.rpt]
puts "BANK_MEMORY_BLOCKS=[llength [get_cells -hier -filter {REF_NAME =~ RAMB*}]]"
puts "BANK_MEMORY_ULTRA=[llength [get_cells -hier -filter {REF_NAME =~ URAM*}]]"

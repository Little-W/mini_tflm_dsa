set root [file normalize [lindex $argv 0]]
set variant [lindex $argv 1]
set out "$root/build/verif/vector/quant_params_area/$variant"
file mkdir $out
set_param general.maxThreads 1
create_project -in_memory -part xc7a200tfbg484-3
read_verilog -sv "$root/rtl/common/memory/regfile.v"
if {$variant eq "reference"} {
    read_verilog -sv "$root/rtl/npu/conv/vector/operand/vector_quant_params.sv"
    set top vector_quant_params
} elseif {$variant eq "candidate"} {
    read_verilog -sv "$root/verif/vector/quant_params_area/vector_quant_params_candidate.sv"
    set top vector_quant_params_candidate
} else {
    error "Unknown variant: $variant"
}
synth_design -top $top -part xc7a200tfbg484-3 -mode out_of_context -generic p_parallel_output=1
create_clock -name clk -period 10.000 [get_ports clk]
set_input_delay 0 -clock clk [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay 0 -clock clk [get_ports -filter {DIRECTION == OUT}]
report_utilization -file "$out/utilization.rpt"
report_timing_summary -delay_type max -max_paths 10 -file "$out/timing.rpt"
report_timing -delay_type max -max_paths 10 -file "$out/paths.rpt"

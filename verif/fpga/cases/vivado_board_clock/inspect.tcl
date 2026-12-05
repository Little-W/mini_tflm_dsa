set project [file normalize [lindex $argv 0]]
open_project $project
open_run synth_1
set cells [get_cells -hierarchical -filter {REF_NAME == soc_top || ORIG_REF_NAME == soc_top}]
puts "SOC_CELLS=$cells"
foreach cell $cells {
    foreach pin [get_pins -of_objects $cell] {
        puts "SOC_PIN name=[get_property NAME $pin] ref=[get_property REF_PIN_NAME $pin] dir=[get_property DIRECTION $pin] clocks=[get_clocks -quiet -of_objects $pin]"
    }
}
exit

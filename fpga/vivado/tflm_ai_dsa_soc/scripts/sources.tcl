set flow_dir [file dirname [file normalize [info script]]]
source [file join $flow_dir npu_config.tcl]
proc rtl_sources_recursive {directory} {
    set files [list]
    foreach entry [glob -nocomplain -directory $directory *] {
        if {[file isdirectory $entry]} {
            lappend files {*}[rtl_sources_recursive $entry]
        } elseif {[file extension $entry] in {.v .sv}} {
            lappend files $entry
        }
    }
    return [lsort $files]
}
if {[file isfile [file join $flow_dir export_sources.tcl]]} {
    source [file join $flow_dir export_sources.tcl]
} else {
    set project_export_dir [file normalize [file join $flow_dir ..]]
    set dsa_root [file normalize [file join $project_export_dir .. .. ..]]

    set ai_root $dsa_root
    set soc_root [file join $dsa_root rtl]
    set pico_root [file join $dsa_root picorv32]
    if {[info exists ::env(PICORV32_ROOT)] && $::env(PICORV32_ROOT) ne ""} {
        set pico_root [file normalize $::env(PICORV32_ROOT)]
    }
    set rtl_root [file join $dsa_root rtl]
    set common_root [file join $rtl_root common]
    set npu_root [file join $rtl_root npu]
    set npu_top_root [file join $npu_root top]
    set npu_control_root [file join $npu_root control]
    set npu_dma_root [file join $npu_root dma]
    set npu_loaders_root [file join $npu_root loaders]
    set npu_compute_root [file join $npu_root compute]
    set npu_buffers_root [file join $npu_root buffers]
    set npu_vector_root [file join $npu_root vector]
    set npu_writeback_root [file join $npu_root writeback]

    set include_dirs [list \
        [file join $dsa_root include] \
        [file join $npu_root ps_compact] \
    ]

    # 各模块单独编译；先读取 package，随后按功能域递归收集全部真实存在的 RTL 源文件。
    set package_sources [list \
        [file join $npu_root conv im2col conv_im2col_pkg.sv] \
        [file join $npu_root conv im2col conv_im2col_frontend_pkg.sv] \
        [file join $npu_vector_root vector_engine_pkg.sv] \
        [file join $npu_vector_root vector_engine_control_pkg.sv] \
        [file join $npu_writeback_root requant requant_pkg.sv] \
        [file join $soc_root soc cpu picorv32_frontend_pkg.sv] \
    ]

    set design_sources [list \
        [file join $project_export_dir rtl fpga_top.sv] \
        [file join $project_export_dir rtl clk_wiz_0_sim_stub.sv] \
        [file join $pico_root picosoc simpleuart.v] \
        [file join $soc_root axi_top npu_axil_reg_if.sv] \
        [file join $soc_root axi_top npu_cmd_fetcher.sv] \
        [file join $soc_root axi_top npu_local_sram_router.sv] \
        [file join $soc_root axi_top npu_axil_top.sv] \
        [file join $soc_root soc_top.sv] \
    ]

    foreach source_file [concat \
        [rtl_sources_recursive $common_root] \
        [rtl_sources_recursive $npu_root] \
        [rtl_sources_recursive [file join $soc_root soc]]] {
        if {$source_file ni $design_sources} {
            lappend design_sources $source_file
        }
    }

    set module_sources [list]
    foreach source_file $design_sources {
        if {$source_file ni $package_sources} { lappend module_sources $source_file }
    }
    set design_sources [concat $package_sources $module_sources]

    set constraint_files [list \
        [file join $project_export_dir constraints tflm_ai_dsa_soc.xdc] \
    ]
}

proc require_files {files label} {
    set missing [list]
    foreach f $files {
        if {![file exists $f]} {
            lappend missing $f
        }
    }
    if {[llength $missing] != 0} {
        puts "Missing $label files:"
        foreach f $missing {
            puts "  $f"
        }
        error "Cannot continue because $label files are missing."
    }
}

# 存储封装和 CPU 模块沿用 .v 文件名，并显式采用 SystemVerilog 解析。
proc set_common_systemverilog {files} {
    foreach source $files {
        if {[file tail $source] in {regfile.v picorv32_npu.v picorv32_pcpi_div.v}} {
            set_property file_type SystemVerilog [get_files $source]
        }
    }
}

require_files $design_sources "RTL"
require_files $constraint_files "constraint"

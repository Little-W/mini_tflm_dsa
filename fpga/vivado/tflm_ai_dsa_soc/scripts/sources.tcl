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
    set npu_writeback_root [file join $npu_root writeback]

    set include_dirs [list \
        [file join $dsa_root include] \
        [file join $npu_root ps_compact] \
    ]

    set design_sources [list \
        [file join $npu_root conv conv_im2col_pkg.sv] \
        [file join $npu_root conv conv_im2col_frontend_pkg.sv] \
        [file join $npu_root conv vector_engine_pkg.sv] \
        [file join $npu_root conv vector_engine_control_pkg.sv] \
        [file join $npu_root conv vector vector_pe.sv] \
        [file join $npu_root conv vector softmax vector_softmax.sv] \
        [file join $npu_root conv vector vector_config_check.sv] \
        [file join $npu_root conv vector writeback vector_writeback.sv] \
        [file join $npu_root conv vector vector_round_shift.sv] \
        [file join $npu_root conv vector vector_scalar_multiplier.sv] \
        [file join $npu_root conv vector operand vector_quant_params.sv] \
        [file join $npu_root conv vector vector_engine.sv] \
        [file join $npu_root conv vector vector_subsystem.sv] \
        [file join $npu_root conv vector control vector_engine_control.sv] \
        [file join $npu_root conv vector control vector_tap_update_select.sv] \
        [file join $npu_root conv vector address vector_engine_address.sv] \
        [file join $npu_root conv vector operand vector_engine_operand_store.sv] \
        [file join $npu_root conv axi_read conv_axi_read_guard.sv] \
        [file join $npu_root conv axi_read conv_axi_read_mux.sv] \
        [file join $npu_root conv axi_read conv_axi_span_reader.sv] \
        [file join $npu_root conv tile_path conv_ia_tile_path.sv] \
        [file join $npu_root conv tile_path conv_ia_write_adapter.sv] \
        [file join $npu_root dma window conv_window_queue.sv] \
        [file join $npu_root dma window s16_window_coalesce.sv] \
        [file join $npu_root conv im2col conv_im2col_frontend.sv] \
        [file join $npu_root conv im2col geometry conv_im2col_geometry.sv] \
        [file join $npu_root conv im2col descriptor conv_im2col_descriptor.sv] \
        [file join $npu_root conv im2col stream conv_im2col_stream.sv] \
        [file join $npu_root conv im2col prefetch conv_im2col_prefetch.sv] \
        [file join $npu_root conv im2col shared conv_coordinate_step.sv] \
        [file join $npu_root dma cache conv_next_use_predictor.sv] \
        [file join $npu_root dma cache metadata conv_cache_metadata_way.sv] \
        [file join $npu_root dma cache conv_sdp_ram.sv] \
        [file join $project_export_dir rtl fpga_top.sv] \
        [file join $project_export_dir rtl clk_wiz_0_sim_stub.sv] \
        [file join $soc_root soc cpu picorv32_npu.v] \
        [file join $pico_root picosoc simpleuart.v] \
        [file join $soc_root axi_top s16_status_capture.sv] \
        [file join $soc_root axi_top npu_axil_reg_if.sv] \
        [file join $soc_root axi_top npu_axil_top.sv] \
        [file join $npu_dma_root block axi_block_dma_arbiter.sv] \
        [file join $npu_dma_root block axi_write_page_guard.sv] \
        [file join $npu_dma_root block axi_dual_block_dma.sv] \
        [file join $npu_dma_root block axi_linear_block_dma.sv] \
        [file join $npu_loaders_root bias bias_loader.sv] \
        [file join $npu_loaders_root bias bias_loader_buffer.sv] \
        [file join $npu_loaders_root bias bias_loader_ctrl.sv] \
        [file join $npu_compute_root bias_mux.sv] \
        [file join $npu_compute_root select_add.sv] \
        [file join $npu_compute_root registered_vector_add.sv] \
        [file join $npu_compute_root compute_core.sv] \
        [file join $npu_loaders_root ia ia_buffer_wrapper.sv] \
        [file join $npu_loaders_root ia ia_loader.sv] \
        [file join $npu_loaders_root ia coordinate ia_ordered_coordinate_same.sv] \
        [file join $npu_loaders_root ia ia_loader_cache_mgr.sv] \
        [file join $npu_loaders_root ia ia_loader_ctrl.sv] \
        [file join $npu_loaders_root ia ia_row_step_register.sv] \
        [file join $npu_loaders_root kernel kernel_loader.sv] \
        [file join $npu_loaders_root kernel kernel_loader_buffer.sv] \
        [file join $npu_loaders_root kernel kernel_loader_ctrl.sv] \
        [file join $npu_control_root npu_controller.sv] \
        [file join $npu_control_root ps_window_scheduler.sv] \
        [file join $npu_control_root ps_capacity_limits.sv] \
        [file join $npu_top_root frame_address_prepare.sv] \
        [file join $npu_top_root npu_task_configuration.sv] \
        [file join $npu_top_root npu_output_pipeline.sv] \
        [file join $npu_top_root bias npu_bias_execution_address.sv] \
        [file join $npu_top_root npu_matrix_engine.sv] \
        [file join $npu_top_root npu_operand_cache_bridge.sv] \
        [file join $npu_top_root npu_top.sv] \
        [file join $npu_writeback_root writer oa_writer.sv] \
        [file join $npu_root ps_compact ps_adaptive_encoder.sv] \
        [file join $npu_root ps_compact ps_adaptive_decoder.sv] \
        [file join $npu_root ps_compact ps_frame_store.sv] \
        [file join $npu_root dma operand_read_cache.sv] \
        [file join $npu_buffers_root ia_ps_shared_ram.sv] \
        [file join $npu_buffers_root vector_shared_store.sv] \
        [file join $npu_buffers_root ps_buffer.sv] \
        [file join $common_root memory pseudo_dual_port_ram.v] \
        [file join $common_root memory regfile.v] \
        [file join $common_root compare add_equal.sv] \
        [file join $common_root arithmetic add3_equal.sv] \
        [file join $common_root logic onehot_check.sv] \
        [file join $common_root arithmetic parallel_prefix_add.sv] \
        [file join $npu_writeback_root requant requant_compute_lane.sv] \
        [file join $npu_writeback_root requant requant_group_buffer.sv] \
        [file join $npu_writeback_root requant vec_requant.sv] \
        [file join $npu_writeback_root s16 vec_s16_to_fifo.sv] \
        [file join $npu_writeback_root s8 vec_s8_to_fifo.sv] \
        [file join $npu_compute_root ws_systolic_array.sv] \
        [file join $npu_compute_root ws_systolic_cell.sv] \
        [file join $soc_root soc cpu pico_native_to_axi.sv] \
        [file join $soc_root soc interconnect soc_axi_interconnect.sv] \
        [file join $soc_root soc bus_buffers soc_axi_pingpong_buffer.sv] \
        [file join $soc_root soc memory soc_axi_ram.sv] \
        [file join $soc_root soc peripherals soc_axil_ctrl.sv] \
        [file join $soc_root soc peripherals soc_axil_simpleuart.sv] \
        [file join $soc_root soc_top.sv] \
    ]

    set constraint_files [list \
        [file join $project_export_dir constraints tflm_ai_dsa_soc.xdc] \
    ]

    # 各模块单独编译；先读取 package，随后保持主模块的显式排列顺序。
    set package_sources [list \
        [file join $npu_root conv conv_im2col_pkg.sv] \
        [file join $npu_root conv conv_im2col_frontend_pkg.sv] \
        [file join $npu_root conv vector_engine_pkg.sv] \
        [file join $npu_root conv vector_engine_control_pkg.sv] \
        [file join $npu_writeback_root requant_pkg.sv] \
        [file join $soc_root soc cpu picorv32_frontend_pkg.sv]]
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
        if {[file tail $source] in {regfile.v pseudo_dual_port_ram.v picorv32_npu.v picorv32_pcpi_div.v}} {
            set_property file_type SystemVerilog [get_files $source]
        }
    }
}

require_files $design_sources "RTL"
require_files $constraint_files "constraint"

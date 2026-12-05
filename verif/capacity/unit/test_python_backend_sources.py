"""Check production entrypoint resources, observer inputs and Python capture fields."""
from pathlib import Path
import re
import sys
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
from unit_paths import configure_temporary_files
configure_temporary_files()
sys.path.insert(0,str(ROOT))
from veri.python_model import build_backend, runtime
from verif.conv.im2col_cache_config.reference import entrypoint_profile, parameter_checks, cache_checks
import test_im2col_cache_config as fixtures


class PythonBackendSourceTests(unittest.TestCase):
    def test_soc_independent_resource_profile(self):
        profile=entrypoint_profile('soc',8192)
        self.assertEqual((profile['pe_count'],profile['window_lanes']),(8,8))
        expected=profile['physical']
        self.assertEqual(expected['ram'],dict(DEPTH=1024,WRITE_WIDTH=64,READ_WIDTH=64))
        self.assertEqual((expected['request_bits'],expected['response_bits']),(272,130))
        self.assertEqual((expected['ram_instances'],expected['data_storage_arrays'],expected['data_storage_bits_per_array']),(2,4,16384))

    def test_python_independent_resource_profile(self):
        profile=entrypoint_profile('python_backend',8192)
        self.assertEqual((profile['pe_count'],profile['window_lanes']),(16,16))
        expected=profile['physical']
        self.assertEqual(expected['ram'],dict(DEPTH=1024,WRITE_WIDTH=64,READ_WIDTH=128))
        self.assertEqual((expected['request_bits'],expected['response_bits']),(272,258))
        self.assertEqual((expected['ram_instances'],expected['data_storage_arrays'],expected['data_storage_bits_per_array']),(2,8,8192))

    def test_cross_entrypoint_resources_are_rejected(self):
        for name,wrong_lanes in (('soc',16),('python_backend',8)):
            profile=entrypoint_profile(name,8192)['physical']
            self.assertFalse(parameter_checks(profile['top'],profile['frontend'],profile['ram'],8192,
                                              window_lanes=wrong_lanes)['ram_parameters'])
        with self.assertRaises(ValueError):entrypoint_profile('unknown',8192)

    def test_soc_and_python_storage_declarations_pass_their_profiles(self):
        python=fixtures.Im2colPhysicalReferenceTests.state()
        self.assertTrue(all(cache_checks(python,8192,window_lanes=16).values()))
        soc=fixtures.Im2colPhysicalReferenceTests.state()
        soc['buffer_arrays_bits']['conv_response_queue']=130
        soc['sequential_declarations']=[item for item in soc['sequential_declarations']
            if item['buffer_category']!='conv_data_cache' or '.g_bank[0].' in item['path'] or '.g_bank[1].' in item['path']]
        for item in soc['sequential_declarations']:
            if item['buffer_category']=='conv_data_cache':item['bits']=16384
        self.assertTrue(all(cache_checks(soc,8192,window_lanes=8).values()))
        self.assertFalse(all(cache_checks(soc,8192,window_lanes=16).values()))
        self.assertFalse(all(cache_checks(python,8192,window_lanes=8).values()))

    def test_backend_source_list_includes_required_bindings(self):
        sources=build_backend.backend_sources()
        self.assertEqual(len(sources),len(set(sources)))
        for name in ('ia_loader_ctrl_observer.sv','vec_s8_to_fifo_observer.sv'):
            self.assertIn(ROOT/'verif/monitors/support'/name,sources)
        self.assertIn(ROOT/'veri/python_model/cycle_probe.sv',sources)

    def test_backend_rejects_missing_required_bindings(self):
        with patch.object(build_backend.runpy,'run_path',return_value={'with_observers':lambda sources,**kwargs:sources}):
            with self.assertRaisesRegex(ValueError,'requires IA loader and output FIFO observers'):
                build_backend.backend_sources()

    def test_backend_hash_inputs_include_observers_and_selection_helpers(self):
        tracked=build_backend.backend_inputs(build_backend.backend_sources())
        for relative in ('verif/monitors/support/ia_loader_ctrl_observer.sv','verif/monitors/support/vec_s8_to_fifo_observer.sv',
                         'verif/monitors/support/sources.py','scripts/rtl/source_files.py','veri/sim/build_paths.py',
                         'veri/python_model/build_backend.py','veri/python_model/cycle_probe.sv'):
            self.assertIn(ROOT/relative,tracked)

    def test_capture_layout_and_sampling_time_are_preserved(self):
        text=(ROOT/'veri/python_model/cycle_probe.sv').read_text()
        indices=[int(index) for index in re.findall(r'scalars\[(\d+)\]\s*=',text)]
        self.assertEqual(indices,list(range(32)))
        self.assertEqual(runtime.SCALARS,[
            'rst_n','calc_start','sa_ready','done_valid','err_code','ia_row_valid','store_weight_req',
            'acc_valid','requant_valid','fifo_full','tile_over','axi_flags','araddr','arlen','rdata',
            'awaddr','awlen','wdata','wstrb','controller_state','ia_l1_switch','ia_tile_start','ia_calc_done',
            'weight_valid','fifo_valid','fifo_ready','ia_dma_done','kernel_dma_done','oa_dma_done',
            'is_mode','int16_output','int16_input'])
        self.assertEqual(runtime.LANES,['ia','weight','acc','requant'])
        self.assertIn('always @(posedge clk)',text);self.assertIn('#1ps;',text)
        self.assertIn('input longint unsigned scalar_values[32]',text)
        for name in ('ia','weight','acc','requant'):
            self.assertIn(f'input int unsigned {name}_values[SIZE]',text)
        self.assertIn('py_capture(SIZE, scalars, ia, weight_data, acc, requant);',text)
        self.assertIn('bind tb_npu_top python_cycle_probe #(.SIZE(SIZE)) u_python_probe (.clk(clk));',text)

    def test_capture_fields_use_current_hierarchy_without_losing_values(self):
        text=(ROOT/'veri/python_model/cycle_probe.sv').read_text()
        fields=dict(re.findall(r'scalars\[(\d+)\]\s*=\s*(.*?);',text,re.S))
        base='$root.tb_npu_top.';matrix=base+'u_dut.u_matrix_engine.';output=matrix+'u_output_pipeline.'
        simple={0:base+'rst_n',1:base+'calc_start',2:base+'sa_ready',3:base+'done_valid',4:base+'err_code',
            5:matrix+'ia_row_valid',6:matrix+'store_weight_req',7:matrix+'acc_data_valid',
            8:output+'requant_out_valid',9:matrix+'fifo_full_flag',10:matrix+'tile_calc_over',
            19:"int'("+matrix+'u_npu_controller.current_state)',20:matrix+'ia_l1_switch',
            21:matrix+'ia_tile_start',22:matrix+'ia_calc_done',23:matrix+'weight_data_valid',
            24:output+'fifo_output_valid',25:output+'fifo_output_ready',26:base+'u_dut.ia_dma_done',
            27:base+'u_dut.kernel_dma_done',28:base+'u_dut.oa_dma_done',29:base+'cfg_dataflow_mode',
            30:base+'cfg_16x8',31:base+'cfg_16bits_ia'}
        for index,name in enumerate(('araddr','arlen','rdata','awaddr','awlen','wdata','wstrb'),12):
            simple[index]=base+'m_axi_'+name
        for index,expression in simple.items():self.assertEqual(fields[str(index)].strip(),expression)
        flags=re.findall(r'\$root\.tb_npu_top\.(m_axi_\w+)',fields['11'])
        self.assertEqual(flags,['m_axi_bready','m_axi_bvalid','m_axi_wlast','m_axi_wready','m_axi_wvalid',
            'm_axi_awready','m_axi_awvalid','m_axi_rlast','m_axi_rready','m_axi_rvalid','m_axi_arready','m_axi_arvalid'])
        for array,signal in (('ia','ia_out'),('weight_data','weight_out'),('acc','acc_data_out')):
            self.assertIn(f"{array}[i] = int'($signed({matrix}{signal}[i]));",text)
        self.assertIn(output+'requant_out_s16[i]',text)
        self.assertIn(base+'u_dut.requant_out[i]',text)

    def test_s16_status_capture_connects_task_events_and_completion(self):
        text=re.sub(r'\s+','',(ROOT/'verif/top/cases/npu_top/tb_npu_top.sv').read_text())
        expected={
            'i_s16_start_ready':'s16_start_ready','i_s16_status_valid':'s16_status[3]',
            'o_s16_task_active':'s16_task_active','o_s16_terminal':'s16_terminal',
            'o_s16_range_event':'s16_range_event','o_s16_bus_event':'s16_bus_event',
            'o_s16_abort_event':'s16_abort_event','o_s16_dma_idle':'s16_dma_idle',
            'o_s16_bridge_idle':'s16_bridge_idle','o_s16_internal_idle':'s16_internal_idle',
            'o_s16_core_reset_active':'s16_core_reset_active',
            'i_start_valid':'calc_start&&sa_ready','i_start_track':'s16_track_start',
            'o_start_ready':'s16_start_ready','i_completion_accepted':'done_valid&&done_ready',
            'i_terminal':'s16_terminal','i_range_task_match':'s16_task_active',
            'i_bus_task_match':'s16_task_active','i_abort_task_match':'s16_task_active',
            'i_range_error':'s16_range_event','i_bus_error':'s16_bus_event','i_abort':'s16_abort_event',
            'i_dma_idle':'s16_dma_idle','i_axi_idle':'s16_axi_idle','i_bridge_idle':'s16_bridge_idle',
            'i_internal_idle':'s16_internal_idle','i_core_reset_active':'s16_core_reset_active',
            'o_status':'s16_status'}
        self.assertIn('s16_status_captureu_s16_status(',text)
        for port,signal in expected.items():self.assertIn(f'.{port}({signal})',text)
        self.assertIn('!m_axi_arvalid&&!m_axi_awvalid&&!m_axi_wvalid&&!m_axi_rready&&!m_axi_bready&&!m_axi_rvalid&&!m_axi_bvalid',text)

    def test_s16_tracking_uses_actual_spatial_configuration(self):
        text=(ROOT/'verif/top/cases/npu_top/tb_npu_top.sv').read_text()
        expression=re.search(r'wire s16_track_start\s*=\s*(.*?);',text,re.S).group(1)
        for name in ('s16_spatial_allowed','cfg_vector_enable','cfg_conv_enable','cfg_vector.vector_s16'):
            self.assertIn('u_dut.'+name,expression)
        for operation in ('DW_S8','AVGPOOL_S8','MAXPOOL_S8'):
            self.assertIn('vector_engine_pkg::'+operation,expression)
        self.assertNotIn('cfg_16bits_ia',expression);self.assertNotIn('cfg_16x8',expression)
        for name in ('actual_mem_s16','golden_mem_s16','CFG_16BITS_IA_IDX','CFG_16X8_IDX'):
            self.assertIn(name,text)

    def test_s16_status_module_is_a_hashed_backend_input(self):
        status=ROOT/'rtl/axi_top/s16_status_capture.sv'
        sources=build_backend.backend_sources()
        self.assertIn(status,sources)
        self.assertIn(status,build_backend.backend_inputs(sources))


if __name__=='__main__':unittest.main()

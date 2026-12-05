"""Configurable im2col storage and spatial-set capacity checks."""
from __future__ import annotations

import json
import copy
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from unit_paths import configure_temporary_files
configure_temporary_files()
sys.path.insert(0, str(ROOT))
from scripts.capacity import config, im2col_cache, menuconfig, model
from scripts.capacity.menuconfig_state import MenuConfigState
from verif.conv.im2col_cache_config.reference import cache_checks, parameter_checks


class Im2colCacheConfiguration(unittest.TestCase):
    def test_supported_capacity_geometry_and_buffer_cost(self):
        previous = None
        for capacity in im2col_cache.BYTE_CHOICES:
            values = config.validate_config({**config.DEFAULTS, "IM2COL_CACHE_BYTES": capacity},
                                            check_budget=False)
            self.assertEqual(values["IM2COL_CACHE_BYTES"], capacity)
            geometry = im2col_cache.geometry(capacity)
            self.assertEqual(geometry["sets"] * 2 * 128, capacity)
            self.assertEqual(geometry["metadata_bits"], capacity // 128 * 173)
            arrays = model.buffer_arrays_bits(4, 16, 12288, bank_count=7,
                                               im2col_cache_bytes=capacity)
            self.assertEqual(arrays["conv_data_cache"], capacity * 8)
            self.assertEqual(arrays["conv_cache_metadata"], capacity // 128 * 173)
            if previous is not None:
                old_capacity, old_arrays = previous
                self.assertEqual(sum(arrays.values()) - sum(old_arrays.values()),
                                  (capacity - old_capacity) // 128 * (1024 + 173) + 2)
            previous = capacity, arrays

    def test_invalid_capacities(self):
        for value in (0, 16, 256, 768, 1023, 65537, 131072, True, 4096.0, "4096"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                config.validate_config({**config.DEFAULTS, "IM2COL_CACHE_BYTES": value},
                                       check_budget=False)

    def test_environment_overrides_and_header(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "npu.mk"
            path.write_text("IM2COL_CACHE_BYTES ?= 2048\n")
            with patch.dict(os.environ, {"IM2COL_CACHE_BYTES": "8192"}):
                values = config.selected_config(path)
                self.assertEqual(values["IM2COL_CACHE_BYTES"], 8192)
            values = {**config.DEFAULTS, **config.read_config(path)}
            self.assertIn("#define NPU_CONFIG_IM2COL_CACHE_BYTES 2048", config.emit_c_header(values))

    def test_menu_saves_capacity_and_displays_size_guidance(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "npu.mk"
            state = MenuConfigState(path)
            state.set_value("IM2COL_CACHE_BYTES", "8 KiB")
            self.assertEqual(state.values["IM2COL_CACHE_BYTES"], 8192)
            state.save()
            self.assertEqual(config.read_config(path)["IM2COL_CACHE_BYTES"], 8192)
        field = next(item for item in menuconfig.FIELDS if item.key == "IM2COL_CACHE_BYTES")
        self.assertTrue(field.byte_size)
        self.assertEqual(field.choices, im2col_cache.BYTE_CHOICES)
        help_text = im2col_cache.help_text(4096)
        self.assertIn("16 sets", help_text)
        self.assertIn("84 / 42", help_text)
        self.assertIn("692 B", help_text)

    def test_capacity_show_reads_selected_cache(self):
        command = [sys.executable, str(ROOT / "scripts/capacity/solve.py"),
                   "--config", str(ROOT / "config/npu.mk"), "--show",
                   "--set", "IM2COL_CACHE_BYTES=8192"]
        result = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True)
        value = json.loads(result.stdout)
        self.assertEqual(value["allocation"]["im2col_cache_geometry"]["data_bytes"], 8192)
        self.assertEqual(value["im2col_cache_guidance"]["band_width_limits"][0],
                         dict(kernel=3, effective_kernel_h=3,
                              s8_k16_max_input_width=168, s16_k16_max_input_width=84))

    def test_solver_preserves_cache_in_budget(self):
        tasks = [dict(M=64, K=64, N=64)]
        result = model.solve(tasks, 131072, bank_bytes=2048, im2col_cache_bytes=16384)
        allocation = result["allocation"]
        self.assertEqual(allocation["im2col_cache_geometry"]["data_bytes"], 16384)
        self.assertEqual(allocation["buffer_arrays_bits"]["conv_data_cache"], 16384 * 8)
        self.assertLessEqual(allocation["buffer_ram_bytes"], 131072)
        with self.assertRaises(ValueError):
            model.solve(tasks, 32768, bank_bytes=2048, im2col_cache_bytes=32768)


class Im2colPhysicalReferenceTests(unittest.TestCase):
    @staticmethod
    def state():
        widths = dict(tags=25, lookup_tags=25, fill_epoch=10, hit_epoch=10,
                      fill_rank=32, hit_rank=32, hint_rank=32, valid=1,
                      rank_source_0=2, rank_source_1=2, rank_source_2=2)
        declarations = []
        for way in range(2):
            prefix = f'cache.g_metadata_way[{way}].u_metadata'
            for name, width in widths.items():
                suffix = (f'.u_rank_source.g_bank[{name[-1]}].u_storage.mem' if name.startswith('rank_source_')
                          else f'.u_{name}.mem')
                declarations.append(dict(path=prefix+suffix, bits=32*width, buffer_category='conv_cache_metadata'))
            for bank in range(4):
                declarations.append(dict(path=f'cache.g_data_way[{way}].u_data.g_bank[{bank}].u_storage.mem',
                                         bits=8192, buffer_category='conv_data_cache'))
        return dict(buffer_arrays_bits=dict(conv_data_cache=65536, conv_cache_metadata=11072,
                    conv_request_queue=272, conv_response_queue=258),
                    module_instances=dict(conv_im2col_frontend=1, conv_read_cache=1,
                        conv_windowed_cache=1, conv_sdp_ram=2), sequential_declarations=declarations)

    @staticmethod
    def parameters():
        return (dict(IM2COL_CACHE_BYTES=8192, CONV_CACHE_SETS=32, CONV_CACHE_WAYS=2, CONV_LINE_BYTES=128),
                dict(CACHE_SETS=32, CACHE_WAYS=2, LINE_BYTES=128, BUS_WIDTH=64,
                     REGISTER_DESCRIPTOR=1, REGISTER_ROW_ADDRESS=1, REGISTER_CACHE_REQUEST=1, CACHE_RESPONSE_DEPTH=2),
                dict(DEPTH=1024, WRITE_WIDTH=64, READ_WIDTH=128))

    def test_metadata_components_are_explicit(self):
        expected = dict(tags=25, lookup_tags=25, fill_epoch=10, hit_epoch=10,
                        fill_rank=32, hit_rank=32, hint_rank=32, valid=1,
                        rank_source_0=2, rank_source_1=2, rank_source_2=2)
        geometry = im2col_cache.geometry(512)
        self.assertEqual(geometry['metadata_components_per_line'], expected)
        self.assertEqual(geometry['metadata_components_bits'], {name:4*width for name,width in expected.items()})
        self.assertEqual(geometry['metadata_bits'], 692)
        self.assertEqual(geometry['metadata_bytes'], 87)

    def test_physical_profiles_cover_all_capacities_and_bus_widths(self):
        for capacity in (512,1024,2048,4096,8192,16384,32768,65536):
            for bus in (32,64):
                for lanes in (4,8,16):
                    profile = im2col_cache.physical_profile(capacity,bus_width=bus,window_lanes=lanes)
                    self.assertEqual(profile['ram'], dict(DEPTH=capacity//8, WRITE_WIDTH=bus, READ_WIDTH=lanes*8))
                    self.assertEqual(profile['ram_instances'],2)
                    self.assertEqual(profile['request_bits'],2*(131+(capacity//256-1).bit_length()))
                    self.assertEqual(profile['response_bits'],2*(8*lanes+1))

    def test_valid_components_and_parameters_pass(self):
        self.assertTrue(all(cache_checks(self.state(),8192).values()))
        self.assertTrue(all(parameter_checks(*self.parameters(),8192).values()))

    def test_missing_candidate_tag_copy_is_rejected(self):
        state=self.state()
        state['sequential_declarations']=[item for item in state['sequential_declarations'] if '.u_lookup_tags.mem' not in item['path']]
        state['buffer_arrays_bits']['conv_cache_metadata']-=1600
        checks=cache_checks(state,8192)
        self.assertFalse(checks['metadata_lookup_tags'])
        self.assertFalse(checks['metadata_array_bits'])

    def test_duplicate_metadata_component_is_rejected(self):
        state=self.state();state['sequential_declarations'].append(copy.deepcopy(state['sequential_declarations'][0]))
        self.assertFalse(cache_checks(state,8192)['metadata_tags'])

    def test_single_entry_queues_are_rejected(self):
        state=self.state();state['buffer_arrays_bits'].update(conv_request_queue=136,conv_response_queue=129)
        checks=cache_checks(state,8192)
        self.assertFalse(checks['request_queue_bits']);self.assertFalse(checks['response_queue_bits'])

    def test_missing_data_ram_way_is_rejected(self):
        state=self.state();state['module_instances']['conv_sdp_ram']=1
        state['sequential_declarations']=[item for item in state['sequential_declarations'] if 'g_data_way[1]' not in item['path']]
        checks=cache_checks(state,8192)
        self.assertFalse(checks['data_ram_ways']);self.assertFalse(checks['data_storage_arrays'])

    def test_stale_geometry_and_ram_parameters_are_rejected(self):
        top,frontend,ram=self.parameters();top.update(CONV_LINE_BYTES=16,CONV_CACHE_SETS=256)
        self.assertFalse(parameter_checks(top,frontend,ram,8192)['top_parameters'])
        top,frontend,ram=self.parameters();ram['DEPTH']=2048
        self.assertFalse(parameter_checks(top,frontend,ram,8192)['ram_parameters'])

    def test_stale_frontend_register_values_are_rejected(self):
        for key,value in (('REGISTER_DESCRIPTOR',0),('REGISTER_ROW_ADDRESS',0),
                          ('REGISTER_CACHE_REQUEST',0),('CACHE_RESPONSE_DEPTH',1)):
            top,frontend,ram=self.parameters();frontend[key]=value
            self.assertFalse(parameter_checks(top,frontend,ram,8192)['frontend_parameters'])

    def test_unknown_metadata_storage_is_rejected(self):
        state=self.state();state['sequential_declarations'].append(dict(path='cache.unexpected.mem',bits=32,buffer_category='conv_cache_metadata'))
        self.assertFalse(cache_checks(state,8192)['known_metadata_arrays'])


class Im2colWorkingSetGuidance(unittest.TestCase):
    @staticmethod
    def analyze(capacity=4096, **overrides):
        arguments = dict(input_h=64, input_w=64, input_channels=16,
                         kernel_h=3, kernel_w=3)
        arguments.update(overrides)
        return im2col_cache.analyze_convolution(capacity, **arguments)

    def test_band_sizes_and_data_width(self):
        self.assertTrue(self.analyze()["band_fits"])
        self.assertFalse(self.analyze(2048)["band_fits"])
        self.assertEqual(self.analyze(2048)["recommended_cache_bytes"], 4096)
        wide = self.analyze(element_bytes=2)
        self.assertEqual(wide["band_peak_lines_per_set"], 3)
        self.assertEqual(wide["recommended_cache_bytes"], 8192)
        self.assertTrue(self.analyze(input_w=32, element_bytes=2)["band_fits"])
        dilated = self.analyze(dilation_h=2)
        self.assertEqual(dilated["effective_kernel_h"], 5)
        self.assertEqual(dilated["recommended_cache_bytes"], 8192)

    def test_tensor_capacity_and_fragment_prefetch_have_separate_conditions(self):
        fragmented = self.analyze(input_h=10, input_w=10, input_channels=64)
        self.assertFalse(fragmented["whole_tensor_data_capacity_fits"])
        self.assertFalse(fragmented["next_s8_fragment_spatial_condition"])
        fitting = self.analyze(8192, input_h=2, input_w=256)
        self.assertTrue(fitting["whole_tensor_data_capacity_fits"])
        self.assertFalse(fitting["next_s8_fragment_spatial_condition"])

    def test_index_eligibility(self):
        for overrides in (dict(input_channels=3), dict(input_base_mod16=8)):
            result = self.analyze(**overrides)
            self.assertFalse(result["spatial_index_eligible"])
            self.assertIsNone(result["band_fits"])
            self.assertIsNone(result["recommended_cache_bytes"])

    def test_band_occupancy_against_enumerated_spatial_sets(self):
        for capacity in (512, 2048, 4096, 8192):
            sets = capacity // 256
            for width in (7, 16, 31, 32, 63, 64, 85):
                for height in (1, 3, 5):
                    for element in (1, 2):
                        channels = 16
                        result = self.analyze(capacity, input_w=width,
                                              kernel_h=height, element_bytes=element)
                        peak = 0
                        for first_row in range(8):
                            start = first_row * width * channels * element
                            end = (first_row + height) * width * channels * element
                            count = [0] * sets
                            for line in range(start // 128, (end + 127) // 128):
                                count[line % sets] += 1
                            peak = max(peak, max(count))
                        self.assertEqual(result["band_peak_lines_per_set"], peak)

    def test_packed_small_pixels_include_row_start(self):
        for capacity in (512, 2048, 4096):
            sets = capacity // 256
            for width in (7, 16, 31, 64):
                for pixel_bytes in (1, 2, 4, 8):
                    result = self.analyze(capacity, input_w=width, input_channels=pixel_bytes)
                    peak = 0
                    for first_row in range(128):
                        start = first_row * width * pixel_bytes
                        end = (first_row + 3) * width * pixel_bytes
                        counts = [0] * sets
                        for line in range(start // 128, (end + 127) // 128):
                            counts[line % sets] += 1
                        peak = max(peak, max(counts))
                    self.assertEqual(result["band_peak_lines_per_set"], peak)


if __name__ == "__main__":
    unittest.main()

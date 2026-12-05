"""Check elaborated cache resources against independently specified physical costs."""
import re
from scripts.capacity import im2col_cache


def entrypoint_profile(name, capacity):
    if name not in ('soc', 'python_backend'):
        raise ValueError('Unknown production entrypoint: '+name)
    pe_count = 8 if name == 'soc' else 16
    lanes = 8 if name == 'soc' else 16
    return dict(pe_count=pe_count, window_lanes=lanes,
                physical=im2col_cache.physical_profile(capacity, bus_width=64, window_lanes=lanes))


def parameter_checks(top, frontend, ram, capacity, *, bus_width=64, window_lanes=16):
    profile = im2col_cache.physical_profile(capacity, bus_width=bus_width, window_lanes=window_lanes)
    return dict(top_parameters=top == profile['top'], frontend_parameters=frontend == profile['frontend'],
                ram_parameters=ram == profile['ram'])


def cache_checks(state, capacity, *, bus_width=64, window_lanes=16):
    profile = im2col_cache.physical_profile(capacity, bus_width=bus_width, window_lanes=window_lanes)
    geometry = profile['geometry']
    arrays = state['buffer_arrays_bits']
    counts = state['module_instances']
    checks = {
        'data_array_bits': arrays.get('conv_data_cache') == capacity * 8,
        'metadata_array_bits': arrays.get('conv_cache_metadata') == geometry['metadata_bits'],
        'request_queue_bits': arrays.get('conv_request_queue') == profile['request_bits'],
        'response_queue_bits': arrays.get('conv_response_queue') == profile['response_bits'],
        'single_input_cache': all(counts.get(name) == 1 for name in
            ('conv_im2col_frontend', 'conv_read_cache', 'conv_windowed_cache')),
        'data_ram_ways': counts.get('conv_sdp_ram') == profile['ram_instances'],
    }
    metadata = {name: [] for name in geometry['metadata_components_bits']}
    metadata_ways = {name: [] for name in metadata}
    data = []
    data_banks = []
    storage_paths = []
    unknown = []
    for declaration in state['sequential_declarations']:
        category = declaration.get('buffer_category')
        if category == 'conv_data_cache':
            data.append(declaration['bits'])
            storage_paths.append(declaration['path'])
            match = re.search(r'\.g_data_way\[(\d+)\]\.u_data\.g_bank\[(\d+)\]\.u_storage\.mem$', declaration['path'])
            if match:data_banks.append(tuple(map(int, match.groups())))
        elif category == 'conv_cache_metadata':
            path = declaration['path']
            storage_paths.append(path)
            name = next((key for key in metadata if path.endswith('.u_' + key + '.mem')), None)
            for index in range(3):
                if path.endswith(f'.u_rank_source.g_bank[{index}].u_storage.mem'):
                    name = f'rank_source_{index}'
            if name is None:unknown.append(path)
            else:
                metadata[name].append(declaration['bits'])
                match = re.search(r'\.g_metadata_way\[(\d+)\]\.u_metadata\.', path)
                if match:metadata_ways[name].append(int(match.group(1)))
    checks['known_metadata_arrays'] = not unknown
    checks['unique_storage_paths'] = len(storage_paths) == len(set(storage_paths))
    checks['data_way_storage'] = sorted(data_banks) == [
        (way, bank) for way in range(profile['ram_instances'])
        for bank in range(profile['data_storage_arrays'] // profile['ram_instances'])]
    checks['data_storage_arrays'] = len(data) == profile['data_storage_arrays'] and all(
        bits == profile['data_storage_bits_per_array'] for bits in data)
    for name, expected in geometry['metadata_components_bits'].items():
        checks['metadata_' + name] = sorted(metadata_ways[name]) == list(range(profile['ram_instances'])) and all(
            bits == expected // profile['ram_instances'] for bits in metadata[name])
    return checks

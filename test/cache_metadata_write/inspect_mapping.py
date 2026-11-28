#!/usr/bin/env python3
"""计算完整缓存至存储器写使能的实际连接级数，包含全部输入与内部状态。"""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import sys

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'scripts/fpga'))
from netlist_metrics import connected_paths,register_origins


def inspect(source,mapped,out):
    out.mkdir(exist_ok=True,parents=True)
    path=mapped/'mapped.json'
    raw=path.read_bytes() if path.exists() else gzip.decompress(path.with_suffix('.json.gz').read_bytes())
    module=json.loads(raw)['modules']['conv_windowed_cache']
    manifest=json.loads((mapped/'manifest.json').read_text())
    metrics=json.loads((mapped/'metrics.json').read_text())
    origins_path=out/'register_origins.json'
    checkpoint=source/'pre_lut.il'
    if not checkpoint.exists():
        checkpoint=source/'pre_lut.il.gz'
    if checkpoint.exists():
        origins=register_origins(checkpoint,'conv_windowed_cache')
        origins_path.write_text(json.dumps(origins,indent=2)+'\n')
    else:
        origins=json.loads(origins_path.read_text())
    for name,origin in origins.items():
        if name in module['cells']:
            module['cells'][name].setdefault('attributes',{})['fpga_register_origin']=origin
    next_bit=1+max(bit for cell in module['cells'].values() for bits in cell['connections'].values()
                   for bit in bits if isinstance(bit,int))

    def observe(name,bit,origin,port=None,index=None):
        nonlocal next_bit
        module['cells'][name]=dict(type='FDRE',parameters={},
            attributes={'fpga_register_origin':origin,'observed_input_port':port,'observed_input_index':index},
            port_directions=dict(C='input',CE='input',R='input',D='input',Q='output'),
            connections=dict(C=module['ports']['clk']['bits'],CE=['1'],R=['0'],D=[next_bit],Q=[bit]))
        next_bit+=1

    for name,port in module['ports'].items():
        if port['direction']=='input' and name!='clk':
            for index,bit in enumerate(port['bits']):
                observe(f'observe_input_{name}_{index}',bit,f'port.{name}[{index}]',name,index)
    assert len(module['netnames']['req_fire']['bits'])==1
    observe('observe_event_req_fire',module['netnames']['req_fire']['bits'][0],'event.req_fire')

    def real_sink(name,cell,pin):return not name.startswith('observe_')
    def rank_sink(name,cell,pin):return real_sink(name,cell,pin) and 'u_rank_source' in name and pin=='WE'
    def all_root(name,cell,pin):return not name.startswith('observe_event_')
    def state_root(name,cell,pin):return not name.startswith('observe_')
    def input_root(name,cell,pin):return name.startswith('observe_input_')
    def fire_root(name,cell,pin):return name=='observe_event_req_fire'
    def valid_root(name,cell,pin):return cell.get('attributes',{}).get('observed_input_port')=='req_valid'
    definitions={
        'state_to_all':(state_root,real_sink),
        'all_inputs_to_all':(input_root,real_sink),
        'all_inputs_and_state_to_all':(all_root,real_sink),
        'state_to_rank_WE':(state_root,rank_sink),
        'all_to_rank_WE':(all_root,rank_sink),
        'req_fire_to_rank_WE':(fire_root,rank_sink),
        'req_valid_to_rank_WE':(valid_root,rank_sink),
    }
    result=dict(parameters=manifest['parameters'],resources=metrics['resources'],
                mapped_sha256=hashlib.sha256(raw).hexdigest(),
                observation_registers_in_resource_counts=False,
                graph_complete=True,combinational_cycle_nodes=[],paths={})
    for name,(roots,sinks) in definitions.items():
        report=connected_paths(module,limit=20,group_limit=20,root_filter=roots,sink_filter=sinks)
        assert report['graph_complete'] and not report['combinational_cycle_nodes']
        (out/(name+'.json')).write_text(json.dumps(report,indent=2)+'\n')
        paths=report['register_to_register_paths']
        result['paths'][name]=dict(depth=report['longest_register_path_cells'],
            startpoint=paths[0]['startpoint'] if paths else None,
            endpoint=paths[0]['endpoint'] if paths else None)
    (out/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
    return result


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--mapped',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args()
    result=inspect(args.source,args.mapped,args.out)
    print(json.dumps(dict(paths={name:data['depth'] for name,data in result['paths'].items()},resources=result['resources'])))

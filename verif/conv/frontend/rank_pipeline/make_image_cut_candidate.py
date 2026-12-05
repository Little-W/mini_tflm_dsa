#!/usr/bin/env python3
"""从已记录的综合输入生成独立的描述符发送候选。"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def digest(data):
    return hashlib.sha256(data).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--source',type=Path,default=ROOT/'build/verification/soc_synthesis_snapshots/snapshot-cxiksygo/rtl/npu/dma/block/axi_dual_block_dma.sv')
    args = parser.parse_args()
    source = args.source.resolve(strict=True)
    original = source.read_bytes()
    if digest(original) != '7adf3f6c40d7b3b720f97520d3f9399c5c3842b0f7880467aac317244ed01164':
        raise RuntimeError('Reference DMA source does not match the recorded synthesis input')
    out, _, _ = prepare_output(parser,args.out,'image_cut_candidate',group='conv')
    text = original.decode('utf-8')
    changes = [
        ('    assign image_descriptor_valid = accept_image && image_command_valid;',
         '    assign image_descriptor_valid = image_command_valid && rd_start && !abort && rd_im2col &&\n'
         '        !conv_cfg_valid && !conv_active && !conv_pending && !linear_busy && !win_busy &&\n'
         '        (!fe_busy || job_conv);'),
        ('                    conv_pending <= !fe_tile_ready; conv_finished <= 1\'b0;',
         '                    conv_pending <= linear_busy || !fe_tile_ready; conv_finished <= 1\'b0;')
    ]
    for old,new in changes:
        if text.count(old)!=1:
            raise RuntimeError('Reference DMA source no longer matches the candidate transformation')
        text=text.replace(old,new,1)
    candidate=out/'axi_dual_block_dma.sv'
    candidate.write_text(text,encoding='utf-8')
    if digest(source.read_bytes())!=digest(original):
        raise RuntimeError('Reference DMA source changed during generation')
    manifest={'reference':str(source),'reference_sha256':digest(original),
              'candidate':str(candidate),'candidate_sha256':digest(candidate.read_bytes()),
              'generator_sha256':digest(Path(__file__).read_bytes()),
              'scope':'isolated synthesis candidate'}
    (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(manifest,indent=2),flush=True)


if __name__=='__main__':
    main()

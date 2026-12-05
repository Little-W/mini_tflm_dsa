#!/usr/bin/env python3
"""Repack saved NMSIS INT16 results without modifying the original references."""
import argparse
from pathlib import Path
import sys
sys.dont_write_bytecode=True
try:
    from .support import ROOT,HERE,digest,hashes,output_directory,record_failures,write_json
except ImportError:
    from support import ROOT,HERE,digest,hashes,output_directory,record_failures,write_json

DEFAULT_RAW=ROOT/'verif/reference_inputs/s16_driver'
DEFAULT_POOL=ROOT/'verif/shared/cases/common_area_opt/s16_pool/engine_frozen/nmsis_engine_vectors.txt'


def variable_cases(sources,target):
    samples=[];selected=[]
    for path in sources:
        indices=[]
        for index,line in enumerate(path.read_text(encoding='ascii').splitlines()):
            fields=line.split()
            if len(fields)!=7:raise ValueError('NMSIS depthwise record requires seven hexadecimal fields')
            values=[int(value,16) for value in fields]
            if any(value<0 or value>=1<<width for value,width in zip(values,(16,8,64,32,16,7,16))):
                raise ValueError('NMSIS depthwise field exceeds its stored width')
            if index<96 or index%97==0:samples.append(fields);indices.append(index)
        selected.append({'path':str(path),'sha256':digest(path),'selected_lines':indices})
    if not samples:raise ValueError('NMSIS depthwise reference is empty')
    position=cases=0
    with target.open('x',encoding='ascii') as stream:
        while position<len(samples):
            count=min(1+cases%16,len(samples)-position)
            stream.write(f'{count:02x} 01 8000 7fff\n')
            for activation,weight,bias,multiplier,_,shift,expected in samples[position:position+count]:
                stream.write(f'{bias} {multiplier} {shift} {expected}\n{activation} {weight}\n')
            position+=count;cases+=1
    return {'pixels':cases,'channels':position,'selected_sources':selected}


def wide_cases(source,target):
    lines=iter(source.read_text(encoding='ascii').splitlines());channels=[]
    for line in lines:
        header=[int(value,16) for value in line.split()]
        if len(header)!=4 or header[1:]!=[1,0x8000,0x7fff] or not 1<=header[0]<=16:
            raise ValueError('Unsupported variable-channel reference header')
        for _ in range(header[0]):
            try:parameters,operands=next(lines),next(lines)
            except StopIteration as error:raise ValueError('Truncated variable-channel reference') from error
            if len(parameters.split())!=4 or len(operands.split())!=2:
                raise ValueError('Invalid variable-channel reference record')
            channels.append((parameters,operands))
    required=sum(17+case%16 for case in range(32))
    if len(channels)<required:raise ValueError('Insufficient channels for all 32 wide cases')
    position=0
    with target.open('x',encoding='ascii') as stream:
        for case in range(32):
            count=17+case%16;stream.write(f'{count:02x} 01 8000 7fff\n')
            for parameters,operands in channels[position:position+count]:stream.write(parameters+'\n'+operands+'\n')
            position+=count
    return {'pixels':32,'channels':position,'source_sha256':digest(source)}


def pool_cases(path):
    tokens=iter(path.read_text(encoding='ascii').split())
    def number():
        try:return int(next(tokens))
        except (StopIteration,ValueError) as error:raise ValueError('Invalid NMSIS pool reference') from error
    count=number()
    if count!=12:raise ValueError('All twelve saved NMSIS pooling cases are required')
    outputs=0
    for _ in range(count):
        h,w,c,kh,kw,stride,pad,lo,hi,oh,ow,mode=[number() for _ in range(12)]
        if min(h,w,c,kh,kw,stride,oh,ow)<=0 or pad<0 or mode not in (0,1) or not -32768<=lo<=hi<=32767:
            raise ValueError('Invalid NMSIS pool dimensions or activation range')
        if (oh,ow)!=((h+2*pad-kh)//stride+1,(w+2*pad-kw)//stride+1):
            raise ValueError('NMSIS pool output dimensions differ')
        for _ in range(h*w*c+oh*ow*c):
            if not -32768<=number()<=32767:raise ValueError('NMSIS pool value exceeds INT16')
        outputs+=oh*ow*c
    if next(tokens,None) is not None:raise ValueError('Unexpected trailing pooling reference data')
    return {'cases':count,'outputs':outputs}


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--raw-root',type=Path,default=DEFAULT_RAW)
    parser.add_argument('--pool-reference',type=Path,default=DEFAULT_POOL)
    args=parser.parse_args(argv)
    raw=args.raw_root.resolve();pool=args.pool_reference.resolve()
    sources=[raw/'nmsis_dw_vectors.txt',raw/'nmsis_dw_midpoints.txt']
    producers=[raw/'generate_nmsis_dw_vectors.c',ROOT/'verif/shared/cases/common_area_opt/s16_pool/nmsis_engine_vectors.cpp']
    nn=ROOT/'drivers/tflm/NMSIS/NN'
    kernels=[nn/'Source/ConvolutionFunctions/riscv_depthwise_conv_s16.c',
             nn/'Source/PoolingFunctions/riscv_avgpool_s16.c',nn/'Source/PoolingFunctions/riscv_max_pool_s16.c',
             nn/'Include/riscv_nnfunctions.h',nn/'Include/riscv_nnsupportfunctions.h']
    inputs=[*sources,pool,*producers,*kernels,Path(__file__),HERE/'support.py']
    before=hashes(inputs)
    out=output_directory(args.out,readonly=(raw,pool),prefix='vectors-')
    variable=out/'s16_nmsis_var_cases.txt';wide=out/'s16_nmsis_wide_cases.txt'
    first=variable_cases(sources,variable);second=wide_cases(variable,wide)
    if first['pixels']!=270:raise ValueError('Expected all 270 variable-channel cases')
    pooling=pool_cases(pool)
    copied=out/'nmsis_engine_vectors.txt';copied.write_bytes(pool.read_bytes())
    after=hashes(inputs)
    if before!=after:raise ValueError('NMSIS reference inputs changed during generation')
    report={'passed':True,'operation':'repack_saved_nmsis_results','nmsis_executed':False,
            'current_nmsis_source_sha256':hashes(kernels),'reference_producer_source_sha256':hashes(producers),
            'inputs_before':before,'inputs_after':after,'variable':first,'wide':second,'pooling':pooling,
            'outputs':hashes((variable,wide,copied))}
    write_json(out/'vectors.json',report)
    print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())

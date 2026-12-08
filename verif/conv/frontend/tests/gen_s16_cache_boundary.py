#!/usr/bin/env python3
"""生成 INT16 缓存字及缓存行边界的前端测试数据。"""
import argparse
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
sys.path.insert(0,str(ROOT/'verif/conv/frontend/model'))
from build_paths import resolve_build_directory
from conv_model import Config, Memory, Tile, direct_im2col


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args();path=resolve_build_directory(args.out)
    if path.exists():raise RuntimeError('输出文件已存在')
    jobs=[]
    for index,base in enumerate((0x1076,0x1078,0x107a,0x107c,0x107e,0x1ffe,0x2000,0x2002)):
        cfg=Config(1,1,17,1,1,1,1,s16=True,base=base)
        values=[((index*1937+i*7919+32768)%65536)-32768 for i in range(17)]
        values[0]=-32768;values[1]=32767
        jobs.append((cfg,values,[Tile(0,0,1,0),Tile(0,16,1,1)]))
    path.parent.mkdir(parents=True,exist_ok=True)
    with path.open('x') as output:
        output.write(f'{len(jobs)}\n')
        for cfg,values,plan in jobs:
            fields=[cfg.base,cfg.h,cfg.w,cfg.cin,cfg.group_c,cfg.go,cfg.kh,cfg.kw,cfg.oh,cfg.ow,
                    cfg.sh,cfg.sw,cfg.dh,cfg.dw,cfg.pt,cfg.pl,cfg.offset,int(cfg.s16),0,0,len(plan),cfg.nbytes]
            output.write(' '.join(map(str,fields))+'\n')
            output.write(' '.join(f'{b:02x}' for b in Memory(cfg,values).data)+'\n')
            for tile in plan:
                output.write(f'{tile.p0} {tile.q0} {tile.rows} {tile.slot}\n')
                for row in direct_im2col(cfg,values,tile,16):output.write(' '.join(map(str,row))+'\n')
    print('S16_CACHE_BOUNDARY_VECTORS jobs=8 tiles=16')


if __name__=='__main__':main()

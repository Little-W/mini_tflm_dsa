"""提供完整缓存元数据检查的生产参数和参考源码。"""
from pathlib import Path
import runpy

def cases(root):
    root=Path(root).resolve()
    here=Path(__file__).resolve().parent
    resolve=runpy.run_path(str(root/'scripts/rtl/source_files.py'))['with_dependencies']
    parameters=dict(SETS=16,WAYS=2,LINE_BYTES=128,BUS_WIDTH=64,READ_WIDTH=64,
        DMA_MAX_BYTES=2048,CACHE_POLICY=3,DEMAND_DEPTH=2,p_defer_retire_shift=1,p_preview_request=1)
    result={}
    for label,first in [('reference',[here/'reference/conv_windowed_cache.sv',here/'reference/conv_cache_metadata_rank_hit.sv']),
                        ('current',[root/'rtl/npu/dma/cache/conv_windowed_cache.sv'])]:
        result[label]=dict(top='conv_windowed_cache',configuration='实际SoC缓存元数据参数',parameters=parameters,
            options=['-D','SYNTHESIS=1','-D','XILINX_FPGA=1']+[f'-G{k}={v}' for k,v in parameters.items()],
            sources=list(map(str,resolve(first,root))))
    return result

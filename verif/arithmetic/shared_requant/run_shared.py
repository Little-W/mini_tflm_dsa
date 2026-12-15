#!/usr/bin/env python3
"""运行矩阵和深度卷积共用重量化的独立验证。"""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
sys.dont_write_bytecode=True

HERE=Path(__file__).resolve().parent
ROOT=next((p for p in HERE.parents if (p/"rtl/npu/writeback/requant/requant_pkg.sv").is_file()),None)
if ROOT is None:
    raise SystemExit("FAIL: 无法找到项目根目录")
ARCHIVE=ROOT/"verif/arithmetic/shared_requant/reference_inputs"
CATALOG_PATH=ARCHIVE/"cases.json"
CATALOG=json.loads(CATALOG_PATH.read_text())
CASES={case["id"]:case for case in CATALOG["cases"]}
GOLDEN=ARCHIVE/"golden_cycles_v2.json"
BUILD_PATHS=ROOT/"veri/sim/build_paths.py"
tool_environment=runpy.run_path(str(BUILD_PATHS))["tool_environment"]
resolve_build_directory=runpy.run_path(str(BUILD_PATHS))["resolve_build_directory"]
sys.path.insert(0,str(ROOT/'verif/tflm/model_benchmark/support'))
from operation_status import record_failures,reserve_attempt,run_process

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def rtl_directory(root):
    root=root.resolve()
    nested=root/"rtl/npu/writeback/requant"
    return nested if nested.is_dir() else root

def checked_tool(name):
    path=shutil.which(name)
    if path is None:
        raise RuntimeError(f"无法找到工具: {name}")
    return str(Path(path).resolve())

def run_command(command,cwd,log,env=None):
    cwd=Path(cwd).resolve()
    if not cwd.is_relative_to((ROOT/"build").resolve()):
        raise RuntimeError("工具运行目录必须位于 build 下")
    environment=tool_environment(cwd,env)
    with log.open("x") as output:
        output.write("$ "+" ".join(map(str,command))+"\n");output.flush()
        result=run_process(list(map(str,command)),timeout=1800,cwd=cwd,stdout=output,stderr=subprocess.STDOUT,env=environment)
        if result.returncode:raise subprocess.CalledProcessError(result.returncode,command)

def interface(path,name):
    code=re.sub(r'//[^\n]*|/\*.*?\*/',' ',path.read_text(),flags=re.S)
    match=re.search(r'\bmodule\s+'+re.escape(name)+r'\b(.*?)\);',code,re.S)
    if match is None:raise RuntimeError('模块接口无法识别: '+str(path))
    return set(re.findall(r'\b\w+\b',match.group(1)))


def select_rtl(root,*,extended=True):
    directory=rtl_directory(root)
    names=("vec_requant.sv","requant_compute_lane.sv","requant_group_buffer.sv")
    files=[directory/name for name in names]
    missing=[str(path) for path in files if not path.is_file()]
    if missing:
        raise RuntimeError("共享重量化所需RTL缺失: "+", ".join(missing))
    multiplier=directory/'requant_shared_multiplier.sv'
    if multiplier.is_file():files.append(multiplier)
    vec=interface(files[0],'vec_requant')
    lane=interface(files[1],'requant_compute_lane')
    required=('BUS_WIDTH','VLEN','MAX_IA_REUSE','p_compute_lanes','p_input_rows','ENABLE_S16',
        'ENABLE_PER_CHANNEL','ENABLE_IS_MODE','clk','rst_n','init_cfg','cfg_per_channel','cfg_dataflow_mode',
        'activation_min_in','activation_max_in','dst_offset_in','multiplier_in','shift_in','k','m','ia_reuse_num_in',
        'cfg_s16','i_group_start','i_group_rows','o_group_ready','in_valid','in_tile_done',
        'in_vec_s32','out_valid','out_tile_done','out_vec_s8','out_vec_s16','load_quant_req',
        'load_quant_granted','quant_params_valid','dma_start','dma_raw_data','dma_raw_valid','dma_is_write',
        'dma_linear_read_mode','dma_base_addr','dma_row_stride','dma_rows_to_read','dma_burst_len_m1',
        'dma_slot_id','dma_use_16bits','dma_lhs_zp','quant_multiplier_lane','quant_shift_lane')
    if extended:required+=('i_group_waiting','i_s16_req_valid','o_s16_cancelled_mask','o_dw_cancelled_mask',
        'i_s16_flush','o_s16_req_ready','o_s16_idle','i_s16_req_tag','i_s16_req_value',
        'i_s16_req_multiplier','i_s16_req_shift','i_s16_req_minimum','i_s16_req_maximum',
        'o_s16_rsp_valid','i_s16_rsp_ready','o_s16_rsp_tag','o_s16_rsp_data','o_s16_rsp_error',
        'o_s16_cancelled','o_s16_cancelled_tag','i_dw_enable','i_dw_valid','o_dw_ready','i_dw_tag',
        'i_dw_accumulator','i_dw_multiplier','i_dw_right','i_dw_mask','i_dw_offset','i_dw_minimum',
        'i_dw_maximum','o_dw_valid','o_dw_tag')
    for token in required:
        if token not in vec:
            raise RuntimeError(f"共享重量化正式接口缺少 {token}: {files[0]}")
    lane_required=('i_valid','i_value','i_multiplier','i_amount','i_s16','o_valid','o_s8','o_s16')
    if extended:lane_required+=('i_wide_mode','i_wide_value','i_wide_shift','o_wide_error')
    if any(token not in lane for token in lane_required):
        raise RuntimeError(f"共享重量化运算接口不完整: {files[1]}")
    return files

def resolve_sources(sources,source_root=ROOT):
    resolver=runpy.run_path(str(ROOT/"scripts/rtl/source_files.py"))["with_dependencies"]
    return resolver(sources,source_root)


def fixed_reference(case,seed):
    golden=json.loads(GOLDEN.read_text())
    if seed!=golden['seed']:raise RuntimeError('矩阵周期检查必须使用固定参考的seed')
    record=golden['cases'][case['id']]
    relative=Path(record['stimulus_path'])
    if relative.is_absolute() or '..' in relative.parts:raise RuntimeError('固定输入路径无效')
    path=(ARCHIVE/relative).resolve()
    if not path.is_relative_to(ARCHIVE.resolve()) or digest(path)!=record['stimulus_compressed_sha256']:
        raise RuntimeError('固定逐拍输入缺失或摘要不符')
    checksum=hashlib.sha256();size=0
    with gzip.open(path,'rb') as stream:
        for block in iter(lambda:stream.read(65536),b''):
            checksum.update(block);size+=len(block)
    if checksum.hexdigest()!=record['stimulus_sha256'] or size!=record['stimulus_cycles']*37*8:
        raise RuntimeError('固定输入内容或周期数不符')
    if record['parameters']!={'VLEN':16,'p_compute_lanes':case['lanes'],'MAX_IA_REUSE':32,'BUS_WIDTH':64}:
        raise RuntimeError('固定参考硬件参数不符')
    return path

def generate_reference(out,seed):
    directory=resolve_build_directory(out/"reference")
    directory.mkdir(parents=True,exist_ok=False)
    source=HERE/"nmsis_lane_vectors.cpp"
    helper=HERE/"host_nmsis_compat.h"
    binary=directory/"nmsis_generator"
    vectors=directory/"nmsis_vectors.txt"
    compiler=checked_tool("g++")
    command=[compiler,"-std=gnu++17","-O2","-D__GNUC_PYTHON__","-include",helper,
             "-I"+str(ROOT/"drivers/tflm/NMSIS/NN/Include"),source,"-o",binary]
    inputs=[source,helper,HERE/"run_shared.py",BUILD_PATHS,*sorted((ROOT/"drivers/tflm/NMSIS/NN/Include").glob("*.h"))]
    before={str(p):digest(p) for p in inputs}
    environment=tool_environment(directory)
    run_command(command,directory,directory/"build.log",env=environment)
    with vectors.open("w") as data:
        generated=run_process([str(binary),str(seed)],timeout=300,cwd=directory,stdout=data,env=environment)
        if generated.returncode:raise subprocess.CalledProcessError(generated.returncode,[str(binary),str(seed)])
    if before!={str(p):digest(p) for p in inputs}:
        raise RuntimeError("生成参考数据期间输入发生变化")
    (directory/"manifest.json").write_text(json.dumps({"case":"nmsis_reference","seed":seed,"samples":201784,
        "inputs":before,"vectors_sha256":digest(vectors),"compiler":compiler,"compiler_sha256":digest(Path(compiler)),
        "compiler_version":subprocess.run([compiler,"--version"],cwd=directory,env=environment,text=True,capture_output=True,check=True).stdout.splitlines()[0],
        "environment":{key:environment[key] for key in ("PATH","TMPDIR","TMP","TEMP","PYTHONDONTWRITEBYTECODE")}},indent=2)+"\n")
    return vectors

def prepare_cycle_sources(directory,seed,*,parameter_output=True):
    directory=resolve_build_directory(directory)
    tb=(ROOT/"verif/arithmetic/cases/requant_time_share/tb.sv").read_text()
    tb=tb.replace("variant==0 ? p_vlen : p_lanes","p_lanes")
    if not parameter_output:
        anchor=',.p_parameter_output(p_parameter_output)'
        if tb.count(anchor)!=1:raise RuntimeError('周期测试的参数观察接口位置发生变化')
        tb=tb.replace(anchor,'',1)
    (directory/"tb.sv").write_text(tb)
    main=(ROOT/"verif/arithmetic/cases/requant_time_share/main.cpp").read_text()
    main=main.replace('#include <algorithm>','#include <algorithm>\n#include <cstdlib>\n#include <fstream>',1)
    main=main.replace("random{0x6198ac43U}",f"random{{{seed}U}}",1)
    anchor="public:\n    Vrequant_time_share_tb dut;"
    replacement='''public:
    uint64_t cycle_trace=14695981039346656037ULL;
    std::ofstream input_trace;
    Check() { const char* path=std::getenv("REQUANT_INPUT_TRACE");if(path)input_trace.open(path,std::ios::binary); }
    void trace_value(uint64_t value) { for(int index=0;index<8;index++) { cycle_trace^=(value>>(8*index))&255U;cycle_trace*=1099511628211ULL; } }
    void input_value(uint64_t value) { for(int index=0;index<8;index++) input_trace.put(char((value>>(8*index))&255U)); }
    ~Check() { std::cerr << "CYCLE_TRACE_FNV64=" << std::hex << cycle_trace << std::dec << "\\n"; }
    Vrequant_time_share_tb dut;'''
    if main.count(anchor)!=1:raise RuntimeError("周期参考测试对象发生变化")
    main=main.replace(anchor,replacement,1)
    anchor="        if(!dut.rst_n || dut.init_cfg){"
    check='''        if(dut.rst_n && !dut.init_cfg) {
            trace_value(dut.group_start && (dut.group_ready&1U));trace_value(dut.input_valid);
            trace_value(dut.group_ready&1U);trace_value(dut.output_valid&1U);trace_value(dut.output_tile_done&1U);
            if(dut.output_valid&1U)for(unsigned lane=0;lane<N;lane++){
                trace_value(dut.output_s8[0][lane]);trace_value(dut.output_s16[0][lane]);
            }
        }
        if(input_trace) {
            input_value(dut.rst_n);input_value(dut.init_cfg);input_value(dut.cfg_per_channel);input_value(dut.cfg_is);
            input_value(dut.cfg_s16);input_value(dut.cfg_min);input_value(dut.cfg_max);input_value(dut.cfg_offset);
            input_value(dut.cfg_multiplier);input_value(dut.cfg_shift);input_value(dut.cfg_rows);input_value(dut.cfg_columns);
            input_value(dut.cfg_reuse);input_value(dut.group_start);input_value(dut.group_rows);input_value(dut.input_valid);
            input_value(dut.input_tile_done);input_value(dut.dma_granted);input_value(dut.dma_raw_valid);
            input_value(dut.dma_raw_data[0]);input_value(dut.dma_raw_data[1]);
            for(unsigned lane=0;lane<N;lane++)input_value(dut.input_data[lane]);
        }
'''
    if main.count(anchor)!=1:raise RuntimeError("周期参考采样位置发生变化")
    main_file=directory/"main.cpp";main_file.write_text(main.replace(anchor,check+anchor,1))
    return directory/"tb.sv",main_file

def run_case(case,rtl,verilator,seed,out,vectors,source_root=ROOT):
    select_rtl(rtl[0].parent,extended=case['kind']=='shared_dw')
    if case['kind']=='cycle_equivalence':fixed_reference(case,seed)
    directory=resolve_build_directory(out/case["id"])
    directory.mkdir(parents=True,exist_ok=False)
    lanes=case["lanes"]
    package=source_root/"rtl/npu/writeback/requant/requant_pkg.sv"
    sources=[package,*rtl]
    if case["kind"]=="shared_dw":
        sources=resolve_sources(sources+[HERE/"tb_shared_dw.sv"],source_root)
        binary=directory/"obj/Vtb_shared_dw"
        command=[verilator,"--binary","--timing","--timescale","1ns/1ps","--assert","-j","1","--top-module","tb_shared_dw",
                 f"-GLANES={lanes}","--Mdir",directory/"obj",*sources]
        run=[binary,f"+verilator+seed+{seed}",f"+NMSIS={vectors}"]
        expected=("NMSIS S16量化参考通过 samples=201784","矩阵、S16和S8深度卷积切换通过",
                  "在途S16与矩阵组仲裁通过","在途S16与S8深度卷积仲裁通过")
        inputs=[*sources,vectors]
    else:
        tb,main_file=prepare_cycle_sources(directory,seed,parameter_output='p_parameter_output' in interface(rtl[0],'vec_requant'))
        sources=resolve_sources([package,*rtl,tb,main_file,ROOT/"verif/monitors/support/requant_group_buffer_observer.sv"],source_root)
        binary=directory/"obj/Vrequant_time_share_tb"
        flags=f"-std=c++20 -O1 -DTEST_VLEN=16 -DTEST_LANES={lanes} -DTEST_REUSE=32 -DTEST_BUS=64"
        command=[verilator,"--cc","--exe","--build","-j","1","--assert","-Wno-fatal","--top-module","requant_time_share_tb",
                 "--Mdir",directory/"obj","-Gp_vlen=16",f"-Gp_lanes={lanes}","-Gp_reuse=32","-Gp_bus_width=64","-CFLAGS",flags,*sources]
        run=[binary];expected=('"passed":true',)
        inputs=[*sources,ROOT/"verif/arithmetic/cases/requant_time_share/tb.sv",ROOT/"verif/arithmetic/cases/requant_time_share/main.cpp",GOLDEN]
        inputs.append(fixed_reference(case,seed))
    inputs.extend([HERE/"run_shared.py",CATALOG_PATH,BUILD_PATHS,ROOT/"scripts/rtl/source_files.py"])
    inputs=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['input_files'](inputs,source_root)
    before={str(path):digest(path) for path in inputs}
    environment=tool_environment(directory)
    result={"case":case["id"],"seed":seed,"lanes":lanes,"reference":case["reference"],
            "rtl_root":str(rtl[0].parent),"verilator":verilator,"verilator_sha256":digest(Path(verilator)),
            "verilator_version":subprocess.run([verilator,"--version"],cwd=directory,env=environment,text=True,capture_output=True,check=True).stdout.strip(),
            "environment":{key:environment[key] for key in ("PATH","TMPDIR","TMP","TEMP","PYTHONDONTWRITEBYTECODE")},
            "inputs":before,"status":"FAIL"}
    try:
        run_command(command,directory,directory/"build.log",env=environment)
        if case["kind"]=="cycle_equivalence":
            environment["REQUANT_INPUT_TRACE"]=str(directory/"stimulus.bin")
        run_command(run,directory,directory/"run.log",env=environment)
        text=(directory/"run.log").read_text()
        if any(marker not in text for marker in expected):raise RuntimeError("测试输出缺少通过标志")
        if case["kind"]=="cycle_equivalence":
            marker="CYCLE_TRACE_FNV64="
            traces=[line.split(marker,1)[1].strip() for line in text.splitlines() if marker in line]
            if len(traces)!=1:raise RuntimeError("逐周期观测摘要缺失")
            result["cycle_trace_fnv64"]=traces[0]
            stimulus=directory/"stimulus.bin"
            if not stimulus.is_file() or stimulus.stat().st_size==0:raise RuntimeError("逐拍输入记录缺失")
            result["stimulus_sha256"]=digest(stimulus)
            golden=json.loads(GOLDEN.read_text())
            reference=golden["cases"][case["id"]]
            reference_path=ARCHIVE/reference["stimulus_path"]
            if not reference_path.is_file() or digest(reference_path)!=reference["stimulus_compressed_sha256"]:
                raise RuntimeError("固定逐拍输入参考缺失或摘要不符")
            if result["stimulus_sha256"]!=reference["stimulus_sha256"]:
                raise RuntimeError("当前逐拍输入与原实现参考不一致")
            if traces[0]!=golden["cases"][case["id"]]["trace_fnv64"]:
                raise RuntimeError("逐周期观测结果与原实现参考不一致")
            result["cycle_reference"]="fixed_original_rtl"
        if before!={str(path):digest(path) for path in inputs}:raise RuntimeError("测试期间输入发生变化")
        result["binary_sha256"]=digest(binary);result["status"]="PASS"
    except (RuntimeError,subprocess.CalledProcessError) as error:
        result["error"]=str(error)
    (directory/"result.json").write_text(json.dumps(result,indent=2,ensure_ascii=False)+"\n")
    print(f"{result['status']} case={case['id']} seed={seed} lanes={lanes} reference={result['reference']}")
    return result["status"]=="PASS"

@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list",action="store_true",help="列出可运行的验证项目")
    parser.add_argument("--case",default="all",choices=["all",*CASES],help="选择验证项目")
    parser.add_argument("--seed",type=int,default=CATALOG["default_seed"])
    parser.add_argument("--out",type=Path)
    parser.add_argument("--verilator",default="verilator")
    parser.add_argument("--rtl-root",type=Path,default=ROOT,help="完整RTL工程根目录")
    args=parser.parse_args(argv)
    if args.list:
        print(json.dumps(CATALOG,indent=2,ensure_ascii=False));return 0
    if not 1<=args.seed<=2147483647:raise RuntimeError("seed必须在1至2147483647之间")
    cases=list(CASES.values()) if args.case=="all" else [CASES[args.case]]
    source_root=args.rtl_root.resolve()
    if not (source_root/'rtl').is_dir():raise RuntimeError('--rtl-root必须是完整RTL工程根目录')
    for case in cases:
        if case['kind']=='cycle_equivalence':fixed_reference(case,args.seed)
    rtl=select_rtl(source_root,extended=any(case['kind']=='shared_dw' for case in cases))
    verilator=checked_tool(args.verilator)
    protected=[ARCHIVE.resolve(),HERE.resolve(),(ROOT/'rtl').resolve(),(ROOT/'drivers/tflm/NMSIS').resolve()]
    if source_root!=ROOT:protected.append(source_root)
    if args.out is None:
        parent=resolve_build_directory(ROOT/'build/verification/arithmetic/shared_requant')
        if any(parent.is_relative_to(path) for path in protected):raise RuntimeError('输出父目录位于只读输入中')
        parent.mkdir(parents=True,exist_ok=True);out=Path(tempfile.mkdtemp(prefix='run-',dir=parent))
    else:
        out=resolve_build_directory(args.out)
        if any(out.is_relative_to(path) or path.is_relative_to(out) for path in protected):raise RuntimeError('输出目录与只读输入重叠')
        out.mkdir(parents=True,exist_ok=False)
    reserve_attempt(out,'.attempt.lock')
    vectors=generate_reference(out,args.seed) if any(case["kind"]=="shared_dw" for case in cases) else None
    results=[run_case(case,rtl,verilator,args.seed,out,vectors,source_root) for case in cases]
    passed=all(results)
    (out/'summary.json').write_text(json.dumps({'passed':passed,'selected_cases':[case['id'] for case in cases],
        'results':results,'source_root':str(source_root),'seed':args.seed},indent=2)+'\n')
    return 0 if passed else 1

if __name__=="__main__":
    try:sys.exit(main())
    except (RuntimeError,OSError,subprocess.CalledProcessError) as error:
        print(f"FAIL: {error}",file=sys.stderr);sys.exit(1)

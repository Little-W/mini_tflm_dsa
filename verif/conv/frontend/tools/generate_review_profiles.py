#!/usr/bin/env python3
"""根据逐项相同的前后诊断结果生成当前配置的审核记录。"""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import runpy

ROOT=Path(__file__).resolve().parents[4]
TESTS=ROOT/'verif/conv/frontend/tests'
FRONTEND=TESTS/'reviewed_frontend_profiles.json'
CONTROL=TESTS/'reviewed_directed_control.json'


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def scope_sha(scope):
    return hashlib.sha256(json.dumps(scope,sort_keys=True,separators=(',',':'),
                                    ensure_ascii=True,allow_nan=False).encode()).hexdigest()


def normalize(lines,root):
    return Counter(line.replace(str(root)+'/', '<ROOT>/') for line in lines)


def require_common_diagnostics(current,reference):
    removed=reference-current
    allowed={f'%Warning-CMPCONST: <ROOT>/rtl/npu/dma/cache/conv_windowed_cache.sv:{line}:{column}: '
             'Comparison is constant due to limited range'
             for line,column in ((1413,29),(1414,25),(1415,26))}
    if current-reference or set(removed)!=allowed or any(count!=1 for count in removed.values()):
        raise RuntimeError('Diagnostics differ beyond the three replaced count assertions')


def previous_reasons(profiles):
    result={}
    for profile in profiles:
        entries=list(profile.get('warnings',[]))
        for group in profile.get('groups',[]):
            for line,column in group['locations']:
                entries.append({key:group[key] for key in ('code','file','message','source_sha256','reason')} |
                               {'line':line,'column':column})
        for item in entries:
            key=tuple(item[k] for k in ('code','file','line','column','message','source_sha256'))
            if key in result and result[key]!=item['reason']:
                raise RuntimeError(f'Conflicting previous review: {key}')
            result[key]=item['reason']
    return result


def explanation(code,file,line,message):
    if code in ('UNUSEDSIGNAL','UNUSEDPARAM'):
        subject=message.split(': ',1)[-1]
        if message.startswith('Bits of signal are not used: '):
            return f'当前参数配置只读取信号{subject}的其他位；指定的位没有读取端。'
        if message.startswith('Bits of function variable are not used: '):
            return f'当前参数配置的函数只使用变量{subject}的其他位；指定的位没有读取端。'
        if message.startswith('Signal is not driven, nor used: '):
            return f'当前参数配置中信号{subject}既没有驱动端也没有读取端，参考版本相同。'
        if message.startswith('Signal is not used: '):
            return f'当前参数配置中信号{subject}没有读取端，参考版本相同。'
        if message.startswith('Parameter is not used: '):
            return f'当前参数配置的展开逻辑没有使用参数{subject}，参考版本相同。'
        raise RuntimeError(f'Unknown unused diagnostic: {message}')
    if code=='BLKSEQ':
        if file=='verif/conv/frontend/tests/tb_conv_control.sv' and line==55:
            return '测试台在观察写入时立即递增written，供任务完成时检查写出数量，不驱动被测RTL。'
        raise RuntimeError(f'Unreviewed blocking assignment: {file}:{line}')
    if code=='PROCASSINIT' and file=='verif/conv/frontend/tests/tb_conv_control.sv':
        return '测试台为写出或周期计数设置初值并在测试过程中更新，该计数不驱动被测RTL。'
    if code=='PINCONNECTEMPTY':
        if file.endswith('conv_ia_tile_path.sv') and line==74:
            return '写适配器使用有效位、数据及坐标，分块完成由fe_done单独报告；此处未使用前端wr_last输出。'
        if file.endswith('conv_windowed_cache.sv') and line==930:
            return '事务由fill_state、req_ready及rsp_last握手控制；span reader的busy输出在此实例未连接。'
    if code=='GENUNNAMED' and file.endswith('conv_im2col_descriptor.sv') and line==1250:
        return '未寄存描述符的生成分支使用自动层次名；层次名可能随源代码结构变化。'
    if code=='WIDTHEXPAND' and file.endswith('regfile.v') and line==13:
        return '定宽RAM样式字符串参数从较短字符串进行零扩展，数据通路位宽不受影响。'
    if code=='CMPCONST':
        if file.endswith('conv_cache_prefetch_priority.sv') and line==30:
            return '预取队列深度为8，3位队首在第7个展开位置不大于7。'
        if file.endswith('conv_cache_request_path.sv') and line in (563,948):
            return '此配置的响应深度为1，请求计数为1位，因此大于1的分支恒为假。'
    if code=='SYNCASYNCNET' and file.endswith('tb_conv_control.sv') and line==8:
        return '测试台同步检查复位，被测前端使用异步复位；测试台在下降沿释放复位。'
    raise RuntimeError(f'No reviewed explanation: {code} {file}:{line}: {message}')


def entries(lines,old):
    values=[]
    for warning in lines:
        match=re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',warning)
        if not match: raise RuntimeError(f'Unrecognized diagnostic: {warning}')
        code,path,line,column,message=match.groups()
        source=Path(path).resolve(strict=True)
        if not source.is_relative_to(ROOT): raise RuntimeError(f'Source outside project: {source}')
        file=str(source.relative_to(ROOT));line=int(line);column=int(column);digest=sha(source)
        key=(code,file,line,column,message,digest)
        reason=old.get(key) or explanation(code,file,line,message)
        values.append(dict(code=code,file=file,line=line,column=column,message=message,
                           source_sha256=digest,reason=reason))
    if len({(x['code'],x['file'],x['line'],x['column'],x['message']) for x in values})!=len(values):
        raise RuntimeError('Duplicate diagnostic')
    return values


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--comparison',type=Path,required=True)
    parser.add_argument('--current',type=Path,required=True)
    parser.add_argument('--reference',type=Path,required=True)
    parser.add_argument('--reference-root',type=Path,required=True)
    parser.add_argument('--current-control',type=Path,required=True)
    parser.add_argument('--reference-control',type=Path,required=True)
    args=parser.parse_args()
    comp=json.loads(args.comparison.resolve(strict=True).read_text())
    if not comp['passed'] or len(comp['cases'])!=8: raise RuntimeError('Diagnostic comparison is incomplete')
    current=args.current.resolve(strict=True);reference=args.reference.resolve(strict=True)
    reference_root=args.reference_root.resolve(strict=True)
    old_data=json.loads(FRONTEND.read_text());old=previous_reasons(old_data['profiles'])
    profiles=[]
    for case in comp['cases']:
        current_status=current/case['configuration']/'rtl_status.json'
        reference_status=reference/case['configuration']/'rtl_status.json'
        if sha(current_status)!=case['current_status_sha256'] or sha(reference_status)!=case['reference_status_sha256']:
            raise RuntimeError('Compared status changed')
        a=json.loads(current_status.read_text());b=json.loads(reference_status.read_text())
        require_common_diagnostics(normalize(a['warnings'],ROOT),normalize(b['warnings'],reference_root))
        scope=a['diagnostic_scope']
        for name,digest in list(scope['configuration_sha256'].items()):
            actual=sha(ROOT/name)
            if name in ('verif/conv/frontend/tools/diagnostics.py','verif/conv/frontend/tools/run_rtl.py'):
                scope['configuration_sha256'][name]=actual
            elif actual!=digest:
                raise RuntimeError(f'Source changed after comparison: {name}')
        summary={key:scope[key] for key in ('top','simulator_kind','simulator_sha256','testbench_sha256','parameters')}
        profiles.append({'name':'reviewed-'+case['configuration'],'scope_sha256':scope_sha(scope),
                         'scope_summary':summary,'warnings':entries(a['warnings'],old),'groups':[]})
    controls=[json.loads((p.resolve(strict=True)/'summary.json').read_text())
              for p in (args.current_control,args.reference_control)]
    if not all(item['numerical_passed'] for item in controls): raise RuntimeError('Control numerical test failed')
    require_common_diagnostics(normalize(controls[0]['warnings'],ROOT),
                               normalize(controls[1]['warnings'],reference_root))
    for name,digest in controls[0]['source_sha256'].items():
        if sha(name)!=digest: raise RuntimeError(f'Control source changed: {name}')
    old_control=json.loads(CONTROL.read_text())
    control={key:old_control[key] for key in ('top','parameters','verilator_options','testbench_sha256')}
    control['configuration_sha256']={name:sha(ROOT/name) for name in old_control['configuration_sha256']}
    control_status=json.loads((args.current.resolve(strict=True)/'directed/artifacts/rtl_control_status.json').read_text())
    command=control_status['command']
    simulator=Path(command[0]).resolve(strict=True)
    if str(simulator) not in controls[0]['source_sha256']:
        raise RuntimeError('Control simulator differs from the measured run')
    control['simulator_sha256']=sha(simulator)
    control['runner_sha256']=sha(ROOT/'verif/conv/frontend/tools/run_directed_rtl.py')
    control['diagnostics_sha256']=sha(ROOT/'verif/conv/frontend/tools/diagnostics.py')
    source_files=[Path(item) for item in command if item.endswith(('.sv','.v'))]
    dependency_api=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    dependency_files=dependency_api['input_files'](source_files,ROOT,include_dirs=[ROOT/'include'])
    control['source_sha256']={str(path.resolve().relative_to(ROOT)):sha(path) for path in dependency_files}
    for name,digest in control['source_sha256'].items():
        recorded=controls[0]['source_sha256'].get(str(ROOT/name))
        if recorded is not None and recorded!=digest:
            raise RuntimeError(f'Control dependency changed: {name}')
    control['warnings']=entries(controls[0]['warnings'],old)
    control['groups']=[]
    files=[(FRONTEND.with_name(FRONTEND.stem+'_additional.json'),{'profiles':profiles}),
           (CONTROL.with_name(CONTROL.stem+'_additional.json'),{'profiles':[control]})]
    if any(path.exists() for path,_ in files): raise FileExistsError('Additional profiles already exist')
    for path,data in files:
        with path.open('x') as stream: stream.write(json.dumps(data,indent=2,ensure_ascii=False)+'\n')
    print('REVIEW_PROFILES_GENERATED',*(str(path) for path,_ in files),flush=True)


if __name__=='__main__':
    main()

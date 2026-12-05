#!/usr/bin/env python3
"""使用已有完整NPU编译参数检查独立候选。"""
import argparse
import ast
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def warnings(text,repo,changed):
    found=[]
    for line in text.splitlines():
        if not line.startswith('%Warning'): continue
        match=re.fullmatch(r'%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)',line)
        if not match: raise RuntimeError(f'Unrecognized warning: {line}')
        kind,filename,row,col,message=match.groups();path=Path(filename).resolve()
        if path.is_relative_to(repo): name=path.relative_to(repo).as_posix()
        elif 'synthesis_monitors' in path.parts or path.parent.name=='monitors': name='monitor/'+path.name
        elif path.name=='tb_latest_operators.sv': name='testbench/'+path.name
        else: name=str(path)
        pos=('', '') if name in changed else (row,col)
        found.append((kind,name,*pos,message))
    return Counter(found)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--template-log',type=Path,required=True)
    parser.add_argument('--template-repo',type=Path,required=True)
    parser.add_argument('--reference-log',type=Path,required=True)
    parser.add_argument('--reference-repo',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args();manifest_path=args.manifest.resolve(strict=True)
    manifest=json.loads(manifest_path.read_text());repo=Path(manifest['candidate']).resolve(strict=True)
    reference=Path(manifest['reference']).resolve(strict=True);source_hashes=manifest['reference_files_sha256']
    changed=manifest['candidate_modified_sha256']
    for name,digest in source_hashes.items():
        if sha(reference/name)!=digest or sha(repo/name)!=changed.get(name,digest):
            raise RuntimeError(f'Source snapshot changed: {name}')
    template=args.template_log.resolve(strict=True);first=template.read_text().splitlines()[0]
    if not first.startswith('COMMAND: '): raise RuntimeError('Compiler command missing')
    command=ast.literal_eval(first.removeprefix('COMMAND: '));template_repo=args.template_repo.resolve(strict=True)
    out,work,env=prepare_output(parser,args.out,'lint_npu_candidate',group='conv')
    monitor_dir=out/'monitors';monitor_dir.mkdir()
    for index,value in enumerate(command):
        if value=='--binary':command[index]='--lint-only'
        if value=='--Mdir':command[index+1]=str(out/'obj')
    for index,value in enumerate(command):
        value=value.replace(str(template_repo),str(repo))
        path=Path(value)
        if path.is_absolute() and 'synthesis_monitors' in path.parts and path.suffix=='.sv':
            source=repo/'verif/monitors/support'/path.name
            copied=monitor_dir/path.name;copied.write_text('`undef SYNTHESIS\n'+source.read_text()+'\n`define SYNTHESIS 1\n')
            value=str(copied)
        command[index]=value
    tracked=[Path(value) for value in command if Path(value).is_absolute() and Path(value).is_file()]
    hashes={str(path):sha(path) for path in tracked}
    proc=subprocess.run(command,cwd=work,env=env,capture_output=True,text=True,timeout=1800)
    text=proc.stdout+proc.stderr;(out/'lint.log').write_text('COMMAND: '+repr(command)+'\n'+text)
    actual=warnings(text,repo,changed);expected=warnings(args.reference_log.read_text(),args.reference_repo.resolve(strict=True),changed)
    added=list((actual-expected).elements());removed=list((expected-actual).elements())
    if any(sha(path)!=digest for path,digest in hashes.items()): raise RuntimeError('Lint inputs changed')
    result={'passed':proc.returncode==0 and not added,'returncode':proc.returncode,
            'new_diagnostics':added,'removed_diagnostics':removed,'source_sha256':hashes,
            'manifest_sha256':sha(manifest_path),'template_log_sha256':sha(template)}
    (out/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
    print('NPU_CANDIDATE_LINT_'+('PASS' if result['passed'] else 'FAIL'),flush=True)
    return 0 if result['passed'] else 1


if __name__=='__main__':
    raise SystemExit(main())

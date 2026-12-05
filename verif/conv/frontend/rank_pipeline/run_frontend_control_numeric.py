#!/usr/bin/env python3
"""运行标准控制测试台并保留全部编译诊断。"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--status',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    status=json.loads(args.status.resolve(strict=True).read_text())
    command=status['command']
    if command.count('--Mdir')!=1 or '--assert' not in command or 'tb_conv_control' not in command:
        raise RuntimeError('Unexpected control test command')
    out,work,env=prepare_output(parser,args.out,'frontend_control_numeric',group='conv')
    command[command.index('--Mdir')+1]=str(out/'obj')
    tracked=[Path(command[0]),*[Path(item) for item in command if item.endswith(('.sv','.v'))],
             Path(__file__).resolve(),args.status.resolve()]
    hashes={str(path):sha(path) for path in tracked}
    proc=subprocess.run(command,cwd=work,env=env,capture_output=True,text=True,timeout=7200)
    build='COMMAND: '+repr(command)+'\n'+proc.stdout+proc.stderr
    (out/'build.log').write_text(build)
    if proc.returncode: raise RuntimeError(f'Control test build failed: {out / "build.log"}')
    binary=out/'obj/Vtb_conv_control'
    proc=subprocess.run([str(binary)],cwd=work,env=env,capture_output=True,text=True,timeout=120)
    (out/'run.log').write_text(proc.stdout+proc.stderr)
    markers=[line for line in proc.stdout.splitlines() if line.startswith('RTL_CONTROL_PASS')]
    if proc.returncode or len(markers)!=1: raise RuntimeError(f'Control test failed: {out / "run.log"}')
    if any(sha(path)!=value for path,value in hashes.items()): raise RuntimeError('Control inputs changed')
    warnings=[line for line in build.splitlines() if line.startswith('%Warning')]
    (out/'summary.json').write_text(json.dumps({'numerical_passed':True,'marker':markers[0],
        'diagnostics_reviewed':False,'warnings':warnings,'source_sha256':hashes,
        'binary_sha256':sha(binary)},indent=2)+'\n')
    print('FRONTEND_CONTROL_NUMERIC_PASS',flush=True)


if __name__=='__main__':
    main()
